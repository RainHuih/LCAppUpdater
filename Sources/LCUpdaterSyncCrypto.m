// LCAppUpdater — cloud-sync envelope encryption (issue #35).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterSyncCrypto.h"

#import <CommonCrypto/CommonCryptor.h>
#import <CommonCrypto/CommonDigest.h>
#import <CommonCrypto/CommonHMAC.h>
#import <CommonCrypto/CommonKeyDerivation.h>
#import <CommonCrypto/CommonRandom.h>
#import <math.h>
#import <string.h>

const NSInteger LCUpdaterSyncEnvelopeVersion = 1;
const NSUInteger LCUpdaterSyncDefaultPBKDF2Iterations = 600000;
const NSUInteger LCUpdaterSyncMinPBKDF2Iterations = 100000;
const NSUInteger LCUpdaterSyncMaxPBKDF2Iterations = 2000000;
const NSUInteger LCUpdaterSyncMaxPlaintextLength = 4 * 1024 * 1024;

NSString *const LCUpdaterSyncCryptoErrorDomain = @"LCUpdaterSyncCryptoErrorDomain";

static const NSUInteger kSyncCryptoSaltLength = 16;
static const NSUInteger kSyncCryptoIVLength = 16;
static const NSUInteger kSyncCryptoKeyLength = 32; // AES-256 and HMAC-SHA256 keys.
static const NSUInteger kSyncCryptoMACLength = CC_SHA256_DIGEST_LENGTH;
static const NSUInteger kSyncCryptoMaxPasswordCharacters = 1024;
static const NSUInteger kSyncCryptoMaxDeviceCharacters = 128;
static const long long kSyncCryptoMaxUpdatedAt = 4102444800LL; // 2100-01-01 UTC.
static NSString *const kSyncCryptoKDFName = @"PBKDF2-HMAC-SHA256";

#pragma mark - Helpers

static void LCSyncCryptoSetError(NSError *_Nullable *_Nullable error,
                       LCUpdaterSyncCryptoError code, NSString *message) {
    if (error) {
        *error = [NSError errorWithDomain:LCUpdaterSyncCryptoErrorDomain
                                     code:code
                                 userInfo:@{NSLocalizedDescriptionKey : message}];
    }
}

static void LCWipe(void *bytes, NSUInteger length) {
    volatile unsigned char *p = (volatile unsigned char *)bytes;
    for (NSUInteger i = 0; i < length; i++) {
        p[i] = 0;
    }
}

static BOOL LCSyncCryptoIsBoolNumber(NSNumber *number) {
    return strcmp([number objCType], @encode(BOOL)) == 0 ||
           strcmp([number objCType], "c") == 0;
}

/// Integer-valued, non-boolean NSNumber within [minValue, maxValue].
static BOOL LCIntegerValue(id _Nullable value, long long minValue, long long maxValue,
                           long long *outValue) {
    if (![value isKindOfClass:[NSNumber class]] || LCSyncCryptoIsBoolNumber((NSNumber *)value)) {
        return NO;
    }
    double d = [(NSNumber *)value doubleValue];
    if (!isfinite(d) || floor(d) != d || d < (double)minValue || d > (double)maxValue) {
        return NO;
    }
    if (outValue) {
        *outValue = (long long)d;
    }
    return YES;
}

static BOOL LCIsValidDevice(id _Nullable value) {
    if (![value isKindOfClass:[NSString class]]) {
        return NO;
    }
    NSString *device = (NSString *)value;
    if (device.length == 0 || device.length > kSyncCryptoMaxDeviceCharacters) {
        return NO;
    }
    if ([device stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceAndNewlineCharacterSet]].length == 0) {
        return NO;
    }
    // An unpaired surrogate (hostile envelope JSON, tampered
    // defaults) has no UTF-8 form: dataUsingEncoding: returns
    // nil and inserting that into the MAC component array
    // crashed. Such a device name is simply invalid.
    if (![device dataUsingEncoding:NSUTF8StringEncoding]) {
        return NO;
    }
    return [device rangeOfCharacterFromSet:
                       [NSCharacterSet controlCharacterSet]].location == NSNotFound;
}

/// Strict canonical base64: rejects whitespace, missing padding and
/// any non-alphabet character by requiring an exact re-encode match.
static NSData *_Nullable LCStrictBase64Decode(id _Nullable value, NSUInteger maxLength) {
    if (![value isKindOfClass:[NSString class]]) {
        return nil;
    }
    NSString *string = (NSString *)value;
    // 4 base64 characters per 3 bytes, plus padding slack.
    if (string.length == 0 || string.length > (maxLength / 3 + 2) * 4) {
        return nil;
    }
    NSData *data = [[NSData alloc] initWithBase64EncodedString:string options:0];
    if (!data || data.length > maxLength) {
        return nil;
    }
    if (![[data base64EncodedStringWithOptions:0] isEqualToString:string]) {
        return nil;
    }
    return data;
}

static void LCAppendLengthPrefixed(NSMutableData *out, NSData *component) {
    uint64_t length = (uint64_t)component.length;
    unsigned char header[8];
    for (NSInteger i = 7; i >= 0; i--) {
        header[i] = (unsigned char)(length & 0xff);
        length >>= 8;
    }
    [out appendBytes:header length:sizeof(header)];
    [out appendData:component];
}

/// Canonical MAC input: domain separator, every header field, then
/// the ciphertext, each length-prefixed. Tampering with any header
/// field (including iter, updatedAt and device) breaks the MAC.
static NSData *LCMACInput(NSUInteger iterations, NSData *salt, NSData *iv,
                          long long updatedAt, NSString *device, NSData *ciphertext) {
    NSMutableData *input = [NSMutableData data];
    NSArray<NSData *> *components = @[
        [@"LCUpdaterSyncEnvelope" dataUsingEncoding:NSUTF8StringEncoding],
        [[NSString stringWithFormat:@"%ld", (long)LCUpdaterSyncEnvelopeVersion]
            dataUsingEncoding:NSUTF8StringEncoding],
        [kSyncCryptoKDFName dataUsingEncoding:NSUTF8StringEncoding],
        [[NSString stringWithFormat:@"%llu", (unsigned long long)iterations]
            dataUsingEncoding:NSUTF8StringEncoding],
        salt ?: [NSData data],
        iv ?: [NSData data],
        [[NSString stringWithFormat:@"%lld", updatedAt]
            dataUsingEncoding:NSUTF8StringEncoding],
        [device dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data],
        ciphertext ?: [NSData data],
    ];
    for (NSData *component in components) {
        LCAppendLengthPrefixed(input, component);
    }
    return input;
}

static NSData *LCHMACSHA256(NSData *key, NSData *data) {
    unsigned char mac[CC_SHA256_DIGEST_LENGTH];
    CCHmac(kCCHmacAlgSHA256, key.bytes, key.length, data.bytes, data.length, mac);
    return [NSData dataWithBytes:mac length:sizeof(mac)];
}

static BOOL LCConstantTimeEqual(NSData *a, NSData *b) {
    if (a.length != b.length) {
        return NO;
    }
    const unsigned char *pa = (const unsigned char *)a.bytes;
    const unsigned char *pb = (const unsigned char *)b.bytes;
    volatile unsigned char diff = 0;
    for (NSUInteger i = 0; i < a.length; i++) {
        diff |= (unsigned char)(pa[i] ^ pb[i]);
    }
    return diff == 0;
}

NSString *_Nullable LCUpdaterSyncNormalizedPassword(NSString *_Nullable password) {
    if (![password isKindOfClass:[NSString class]]) {
        return nil;
    }
    NSString *normalized =
        [password precomposedStringWithCanonicalMapping] ?: password;
    if (![normalized dataUsingEncoding:NSUTF8StringEncoding]) {
        return nil;
    }
    return normalized;
}

/// Derives the full 64 bytes of key material. Caller owns wiping
/// the returned mutable copy when it is no longer needed.
static NSMutableData *_Nullable LCDeriveKeyDataInternal(NSString *password,
                                                        NSData *salt,
                                                        NSUInteger iterations) {
    NSMutableData *passwordData =
        [[password dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    if (!passwordData || passwordData.length == 0 || passwordData.length > 4096) {
        return nil;
    }
    NSMutableData *derived = [NSMutableData dataWithLength:kSyncCryptoKeyLength * 2];
    int status = CCKeyDerivationPBKDF(
        kCCPBKDF2, (const char *)passwordData.bytes, passwordData.length,
        (const uint8_t *)salt.bytes, salt.length, kCCPRFHmacAlgSHA256,
        (uint32_t)iterations, (uint8_t *)derived.mutableBytes, derived.length);
    LCWipe(passwordData.mutableBytes, passwordData.length);
    if (status != kCCSuccess) {
        LCWipe(derived.mutableBytes, derived.length);
        return nil;
    }
    return derived;
}

/// Splits 64-byte key material into encryption and MAC keys.
static BOOL LCSplitKeyData(NSData *keyData, NSMutableData *encryptionKey,
                           NSMutableData *macKey) {
    if (keyData.length != kSyncCryptoKeyLength * 2) {
        return NO;
    }
    [encryptionKey setData:[keyData subdataWithRange:NSMakeRange(0, kSyncCryptoKeyLength)]];
    [macKey setData:[keyData subdataWithRange:NSMakeRange(kSyncCryptoKeyLength, kSyncCryptoKeyLength)]];
    return YES;
}

static NSData *_Nullable LCCrypt(CCOperation operation, NSData *key, NSData *iv,
                                 NSData *input) {
    NSUInteger capacity = input.length + kCCBlockSizeAES128;
    NSMutableData *output = [NSMutableData dataWithLength:capacity];
    size_t moved = 0;
    CCCryptorStatus status = CCCrypt(
        operation, kCCAlgorithmAES, kCCOptionPKCS7Padding, key.bytes, key.length,
        iv.bytes, input.bytes, input.length, output.mutableBytes, capacity, &moved);
    if (status != kCCSuccess) {
        LCWipe(output.mutableBytes, output.length);
        return nil;
    }
    output.length = moved;
    return output;
}

#pragma mark - Password assessment

@interface LCUpdaterSyncPasswordAssessment ()
- (instancetype)initInternal;
@property (nonatomic, readwrite) NSInteger score;
@property (nonatomic, readwrite) LCUpdaterSyncPasswordIssue issues;
@property (nonatomic, readwrite) NSArray<NSString *> *issueCodes;
@property (nonatomic, readwrite, getter=isAcceptable) BOOL acceptable;
@end

@implementation LCUpdaterSyncPasswordAssessment
- (instancetype)initInternal {
    return [super init];
}
@end

static NSSet<NSString *> *LCCommonPasswords(void) {
    // Embedded blocklist of widely used passwords (lowercase).
    // Exact/variant matching only; this is a floor, not a strength proof.
    return [NSSet setWithArray:@[
        @"123456", @"123456789", @"12345678", @"12345", @"1234567", @"1234567890",
        @"111111", @"123123", @"1234", @"password", @"password1", @"password123",
        @"qwerty", @"qwerty123", @"qwertyuiop", @"abc123", @"abcd1234", @"1q2w3e4r",
        @"1q2w3e", @"qazwsx", @"zxcvbnm", @"asdfghjkl", @"iloveyou", @"monkey",
        @"dragon", @"football", @"baseball", @"sunshine", @"master", @"shadow",
        @"superman", @"batman", @"michael", @"jennifer", @"jordan", @"hunter",
        @"charlie", @"thomas", @"daniel", @"jessica", @"pepper", @"123456a",
        @"a123456", @"aa123456", @"admin", @"admin123", @"administrator", @"root",
        @"welcome", @"welcome1", @"welcome123", @"login", @"passw0rd", @"p@ssw0rd",
        @"letmein", @"princess", @"solo", @"starwars", @"freedom", @"whatever",
        @"trustno1", @"killer", @"computer", @"internet", @"samsung", @"korean",
        @"naruto", @"lol123", @"password1234", @"changeme", @"secret", @"secret123",
        @"default", @"guest", @"user", @"test", @"test123", @"demo", @"abcd",
        @"aaaaaa", @"000000", @"654321", @"987654321", @"87654321", @"112233",
        @"121212", @"123321", @"666666", @"7777777", @"88888888", @"999999",
        @"woaini", @"woaini1314", @"5201314", @"1314520", @"q123456", @"qq123456",
        @"a12345", @"123qwe", @"qwe123", @"qweasd", @"asdf1234", @"zxcv1234",
        @"maggie", @"ginger", @"marlboro", @"diamond", @"golden", @"silver",
        @"bronze", @"happy", @"happy123", @"summer", @"winter", @"spring",
        @"autumn", @"flower", @"purple", @"orange", @"banana", @"apple123",
        @"soccer", @"hockey", @"tennis", @"guitar", @"piano123", @"music123",
        @"hello123", @"hello", @"world123", @"google", @"facebook", @"twitter",
        @"instagram", @"youtube", @"apple", @"samsung123", @"iphone", @"android",
        @"pokemon", @"minecraft", @"fortnite", @"roblox", @"naruto123", @"lol",
        @"love123", @"lovely", @"angel", @"angela", @"baby123", @"sweetie",
        @"qwerty12345", @"zxcvbn", @"asdf", @"qazwsxedc", @"123qweasd",
        @"a1234567", @"abc1234", @"abcd12345", @"aaa111", @"111222",
        @"11223344", @"12344321", @"102030", @"1122334455", @"123654",
        @"147258", @"159753", @"123789", @"456789", @"789456", @"741852",
        @"963852", @"520520", @"131313", @"12121212", @"12341234",
        @"password2", @"password12", @"pass123", @"pass1234", @"passw0rd1",
        @"p@ssword", @"p@ssw0rd123", @"changeme123", @"welcome1234",
        @"admin1234", @"administrator1", @"root123", @"toor", @"guest123",
        @"user123", @"test1234", @"demo123", @"sample", @"example",
        @"secret1", @"secret12", @"mysecret", @"topsecret", @"s3cret",
        @"letmein123", @"open123", @"sesame", @"opensesame", @"magic",
        @"dragon123", @"monkey123", @"tiger", @"tiger123", @"lion",
        @"bear", @"wolf", @"eagle", @"falcon", @"shark", @"snake",
        @"panther", @"jaguar", @"cobra", @"viper", @"phoenix", @"wizard",
        @"warrior", @"knight", @"hunter123", @"killer123", @"ghost",
        @"shadow123", @"darkness", @"midnight", @"sunshine123", @"rainbow",
        @"butterfly", @"flower123", @"rose", @"tulip", @"daisy", @"lily",
        @"jasmine", @"violet", @"purple123", @"pink", @"blue123", @"green",
        @"yellow", @"black", @"white", @"golden123", @"silver123",
        @"diamond123", @"crystal", @"emerald", @"ruby", @"sapphire",
        @"football123", @"baseball123", @"basketball", @"hockey123",
        @"tennis123", @"golf", @"golf123", @"fishing", @"hunting",
        @"racing", @"nascar", @"yankees", @"lakers", @"cowboys",
        @"patriots", @"steelers", @"packers", @"broncos", @"raiders",
        @"superman123", @"batman123", @"spiderman", @"ironman", @"hulk",
        @"thor", @"avengers", @"starwars123", @"jedi", @"vader", @"yoda",
        @"harrypotter", @"hogwarts", @"gandalf", @"frodo", @"matrix",
        @"terminator", @"robocop", @"predator", @"alien", @"avatar",
        @"michael123", @"jennifer123", @"jessica123", @"ashley", @"amanda",
        @"nicole", @"michelle", @"kimberly", @"elizabeth", @"rebecca",
        @"samantha", @"stephanie", @"christina", @"danielle", @"rachel",
        @"lauren", @"megan", @"brittany", @"amber", @"crystal123",
        @"andrew", @"joshua", @"matthew", @"nicholas", @"jonathan",
        @"christopher", @"anthony", @"william", @"richard", @"charles",
        @"joseph", @"thomas123", @"donald", @"george", @"kenneth",
        @"steven", @"edward", @"brian", @"ronald", @"kevin", @"jason",
        @"jeffrey", @"ryan", @"jacob", @"gary", @"eric", @"stephen",
        @"jonathan123", @"larry", @"justin", @"scott", @"brandon",
        @"benjamin", @"samuel", @"gregory", @"alexander", @"patrick",
        @"frank", @"raymond", @"jack", @"dennis", @"jerry", @"tyler",
        @"aaron", @"jose", @"adam", @"nathan", @"henry", @"douglas",
        @"zachary", @"kyle", @"noah", @"ethan", @"jeremy", @"walter",
        @"christian", @"keith", @"roger", @"terry", @"austin", @"sean",
        @"gerald", @"carl", @"harold", @"jordan123", @"bryan", @"billy",
        @"bruce", @"gabriel", @"logan", @"alan", @"juan", @"albert",
        @"willie", @"philip", @"arthur", @"lawrence", @"dylan", @"jesse",
        @"jordan23", @"mickey", @"minnie", @"donald123", @"goofy",
        @"scooby", @"pokemon123", @"pikachu", @"charizard", @"mario",
        @"luigi", @"zelda", @"sonic", @"minecraft123", @"fortnite123",
        @"roblox123", @"gamer", @"gaming", @"player", @"winner",
        @"champion", @"legend", @"master123", @"king", @"queen",
        @"prince", @"princess123", @"royal", @"crown", @"throne",
        @"computer123", @"internet123", @"google123", @"yahoo", @"hotmail",
        @"gmail", @"outlook", @"facebook123", @"twitter123", @"instagram123",
        @"youtube123", @"netflix", @"spotify", @"amazon", @"microsoft",
        @"apple1234", @"iphone123", @"android123", @"samsung1234",
        @"huawei", @"xiaomi", @"oppo", @"vivo", @"lenovo", @"dell",
        @"summer123", @"winter123", @"spring123", @"autumn123", @"fall",
        @"january", @"february", @"march", @"april", @"may123", @"june",
        @"july", @"august", @"september", @"october", @"november",
        @"december", @"monday", @"tuesday", @"wednesday", @"thursday",
        @"friday", @"saturday", @"sunday", @"happy1234", @"smile",
        @"smiley", @"laugh", @"funny", @"crazy", @"cool123", @"awesome",
        @"amazing", @"beautiful", @"pretty", @"sexy", @"hot123", @"love",
        @"loveme", @"iloveyou123", @"sweet", @"sweet123", @"honey",
        @"darling", @"baby", @"babygirl", @"cutie", @"angel123",
        @"devil", @"demon", @"hell", @"heaven", @"god123", @"jesus",
        @"christ", @"bible", @"church", @"faith", @"hope", @"grace",
        @"mercy", @"blessed", @"spirit", @"soul", @"heart", @"forever",
        @"always", @"never", @"dream", @"dreamer", @"wish", @"star",
        @"moon", @"sun123", @"earth", @"mars", @"venus", @"jupiter",
        @"galaxy", @"cosmos", @"universe", @"planet", @"ocean", @"sea",
        @"river", @"lake", @"mountain", @"forest", @"island", @"beach",
        @"sunset", @"sunrise", @"thunder", @"lightning", @"storm",
        @"rain123", @"snow", @"snow123", @"fire123", @"flame", @"blaze",
        @"inferno", @"phoenix123", @"dragonfly", @"firefly", @"butter",
        @"chocolate", @"coffee", @"coffee123", @"tea123", @"beer",
        @"wine", @"whiskey", @"vodka", @"pizza", @"burger", @"cookie",
        @"candy", @"sugar", @"honey123", @"peanut", @"banana123",
        @"orange123", @"strawberry", @"cherry", @"peach", @"mango",
        @"lemon", @"melon", @"grape", @"kiwi", @"panda", @"koala",
        @"tiger1234", @"elephant", @"giraffe", @"zebra", @"horse",
        @"dog123", @"cat123", @"puppy", @"kitty", @"rabbit", @"bunny",
        @"turtle", @"fish123", @"shark123", @"whale", @"dolphin",
        @"penguin", @"owl123", @"fox123", @"deer", @"moose", @"buffalo",
        @"woaini123", @"5201314520", @"1314521", @"5211314", @"7758258",
        @"123456789a", @"a123456789", @"aa123123", @"abc123456",
        @"q1234567", @"qq123123", @"woaini520", @"xiaomi123", @"huawei123",
        @"taobao", @"weixin", @"alipay", @"baidu", @"tencent", @"wang123",
        @"li123456", @"zhang123", @"liu123", @"chen123", @"yang123",
        @"huang123", @"zhou123", @"wu123456", @"xu123456", @"sun123456",
        @"london", @"paris", @"tokyo", @"berlin", @"madrid", @"rome",
        @"vienna", @"prague", @"warsaw", @"budapest", @"athens", @"dublin",
        @"lisbon", @"oslo", @"stockholm", @"helsinki", @"copenhagen",
        @"amsterdam", @"brussels", @"zurich", @"geneva", @"munich",
        @"hamburg", @"cologne", @"frankfurt", @"stuttgart", @"dresden",
        @"leipzig", @"hannover", @"bremen", @"dortmund", @"essen",
        @"newyork", @"losangeles", @"chicago", @"houston", @"phoenix",
        @"dallas", @"austin", @"seattle", @"denver", @"boston", @"miami",
        @"atlanta", @"detroit", @"portland", @"lasvegas", @"memphis",
        @"nashville", @"baltimore", @"milwaukee", @"albuquerque", @"tucson",
        @"fresno", @"sacramento", @"kansas", @"omaha", @"tulsa", @"arlington",
        @"cleveland", @"wichita", @"bakersfield", @"tampa", @"aurora",
        @"anaheim", @"riverside", @"stockton", @"lexington", @"henderson",
        @"beijing", @"shanghai", @"guangzhou", @"shenzhen", @"chengdu",
        @"hangzhou", @"wuhan", @"xian", @"nanjing", @"tianjin", @"chongqing",
        @"suzhou", @"changsha", @"zhengzhou", @"dongguan", @"qingdao",
        @"shenyang", @"ningbo", @"kunming", @"dalian", @"xiamen", @"hefei",
        @"foshan", @"fuzhou", @"harbin", @"jinan", @"wenzhou", @"changchun",
        @"shijiazhuang", @"taiyuan", @"nanchang", @"guiyang", @"nanning",
        @"lanzhou", @"haikou", @"yinchuan", @"xining", @"hohhot", @"lhasa",
        @"urumqi", @"hongkong", @"taipei", @"macau", @"singapore", @"bangkok",
        @"jakarta", @"manila", @"hanoi", @"kualalumpur", @"seoul", @"osaka",
        @"kyoto", @"nagoya", @"yokohama", @"kobe", @"fukuoka", @"sapporo",
        @"mumbai", @"delhi", @"bangalore", @"chennai", @"kolkata", @"hyderabad",
        @"pune", @"ahmedabad", @"jaipur", @"lucknow", @"kanpur", @"nagpur",
        @"indore", @"bhopal", @"patna", @"vadodara", @"ghaziabad", @"ludhiana",
        @"agra", @"nashik", @"faridabad", @"meerut", @"rajkot", @"kalyan",
        @"vasai", @"varanasi", @"srinagar", @"aurangabad", @"dhanbad",
        @"amritsar", @"allahabad", @"ranchi", @"howrah", @"coimbatore",
        @"jabalpur", @"gwalior", @"vijayawada", @"jodhpur", @"madurai",
        @"raipur", @"kota", @"guwahati", @"chandigarh", @"solapur", @"hubli",
        @"mysore", @"tiruchirappalli", @"bareilly", @"aligarh", @"tiruppur",
        @"gurgaon", @"moradabad", @"jalandhar", @"bhubaneswar", @"salem",
        @"mira", @"warangal", @"thiruvananthapuram", @"guntur", @"bhiwandi",
        @"saharanpur", @"gorakhpur", @"bikaner", @"amravati", @"noida",
        @"jamshedpur", @"bhilai", @"cuttack", @"firozabad", @"kochi",
        @"nellore", @"bhavnagar", @"dehradun", @"durgapur", @"asansol",
        @"rourkela", @"nanded", @"kolhapur", @"ajmer", @"akola", @"gulbarga",
        @"jamnagar", @"ujjain", @"loni", @"siliguri", @"jhansi", @"ulhasnagar",
        @"jammu", @"sangli", @"mangalore", @"erode", @"belgaum", @"ambattur",
        @"tirunelveli", @"malegaon", @"gaya", @"jalgaon", @"udaipur",
        @"maheshtala", @"durg", @"kozhikode", @"akola123", @"kurnool",
        @"rajahmundry", @"bokaro", @"south", @"north", @"east", @"west",
        @"central", @"upper", @"lower", @"great", @"little", @"big123",
        @"small", @"large", @"huge", @"tiny", @"giant", @"mega", @"super",
        @"ultra", @"hyper", @"turbo", @"power", @"force", @"energy",
        @"electric", @"thunder123", @"lightning123", @"storm123", @"rain",
        @"snowball", @"iceberg", @"glacier", @"volcano", @"earthquake",
        @"tsunami", @"hurricane", @"tornado", @"cyclone", @"typhoon",
        @"monsoon", @"avalanche", @"wildfire", @"flood", @"drought",
        @"desert", @"jungle", @"savanna", @"tundra", @"glacier123",
        @"canyon", @"cliff", @"valley", @"plateau", @"peninsula", @"harbor",
        @"lagoon", @"waterfall", @"glacierbay", @"meadow", @"prairie",
        @"woodland", @"rainforest", @"wetland", @"marsh", @"swamp", @"bog",
        @"oasis", @"dune", @"reef", @"atoll", @"fjord", @"glade", @"grove",
        @"orchard", @"vineyard", @"garden", @"park123", @"plaza", @"square",
        @"avenue", @"boulevard", @"street", @"road123", @"bridge", @"tunnel",
        @"tower", @"castle", @"palace", @"temple", @"church123", @"mosque",
        @"synagogue", @"cathedral", @"chapel", @"monastery", @"abbey",
        @"fortress", @"citadel", @"bastion", @"stronghold", @"keep123",
        @"dungeon", @"labyrinth", @"maze123", @"puzzle", @"riddle", @"enigma",
        @"mystery", @"secret1234", @"hidden", @"lost123", @"found123",
        @"treasure", @"gold123", @"silver1234", @"bronze123", @"copper",
        @"iron123", @"steel", @"titanium", @"platinum", @"diamond1234",
        @"emerald123", @"ruby123", @"sapphire123", @"topaz", @"opal",
        @"pearl", @"jade", @"amber123", @"coral", @"ivory", @"ebony",
        @"mahogany", @"teak", @"cedar", @"pine123", @"oak123", @"maple",
        @"birch", @"willow", @"elm123", @"ash123", @"beech", @"chestnut",
        @"walnut", @"hazel", @"alder", @"poplar", @"sycamore", @"magnolia",
        @"dogwood", @"redwood", @"sequoia", @"juniper", @"cypress", @"fir123",
        @"spruce", @"hemlock", @"larch", @"yew123", @"holly", @"mistletoe",
        @"ivy123", @"fern123", @"moss123", @"lichen", @"algae", @"kelp",
        @"bamboo", @"palm123", @"cactus", @"agave", @"aloe123", @"yucca",
        @"joshua123", @"saguaro", @"ocotillo", @"mesquite", @"creosote",
        @"sagebrush", @"tumbleweed", @"wildflower", @"bluebonnet", @"poppy",
        @"sunflower", @"daisy123", @"tulip123", @"rose123", @"lily123",
        @"iris123", @"violet123", @"pansy", @"petunia", @"marigold",
        @"zinnia", @"cosmos123", @"aster", @"dahlia", @"chrysanthemum",
        @"hydrangea", @"azalea", @"rhododendron", @"camellia", @"gardenia",
        @"jasmine123", @"lilac", @"lavender", @"rosemary", @"thyme",
        @"basil123", @"oregano", @"parsley", @"cilantro", @"dill123",
        @"mint123", @"sage123", @"tarragon", @"chive", @"fennel", @"anise",
        @"caraway", @"cumin", @"coriander", @"turmeric", @"ginger123",
        @"cinnamon", @"nutmeg", @"clove", @"cardamom", @"saffron", @"vanilla",
        @"cocoa123", @"coffee1234", @"espresso", @"latte", @"cappuccino",
        @"mocha", @"macchiato", @"americano", @"cortado", @"flatwhite",
        @"affogato", @"ristretto", @"lungo", @"doppio", @"conpanna",
    ]];
}

static NSString *LCLeetDecoded(NSString *lowercase) {
    NSMutableString *decoded = [NSMutableString stringWithCapacity:lowercase.length];
    for (NSUInteger i = 0; i < lowercase.length; i++) {
        unichar c = [lowercase characterAtIndex:i];
        switch (c) {
            case '@': case '4': c = 'a'; break;
            case '8': c = 'b'; break;
            case '3': c = 'e'; break;
            case '6': c = 'g'; break;
            case '1': case '!': case '|': c = 'i'; break;
            case '0': c = 'o'; break;
            case '$': case '5': c = 's'; break;
            case '7': case '+': c = 't'; break;
            case '2': c = 'z'; break;
            default: break;
        }
        [decoded appendFormat:@"%C", c];
    }
    return decoded;
}

static NSString *LCStrippingTrailingNonLetters(NSString *string) {
    NSCharacterSet *letters = [NSCharacterSet letterCharacterSet];
    NSUInteger end = string.length;
    while (end > 0 && ![letters characterIsMember:[string characterAtIndex:end - 1]]) {
        end--;
    }
    return [string substringToIndex:end];
}

static NSString *LCStrippingLeadingNonLetters(NSString *string) {
    NSCharacterSet *letters = [NSCharacterSet letterCharacterSet];
    NSUInteger start = 0;
    while (start < string.length &&
           ![letters characterIsMember:[string characterAtIndex:start]]) {
        start++;
    }
    return [string substringFromIndex:start];
}

/// Letters only: Password2026! / 2026Password! / P@ssw0rd!2026
/// all reduce to the dictionary word they decorate. Leet decoding
/// runs first so @/0/1 substitutions become letters before the
/// digit/symbol strip; the raw letters-only form is also tried so
/// a trailing digit that is not leet (Summer2) still reduces.
static NSString *LCLettersOnly(NSString *string) {
    NSCharacterSet *letters = [NSCharacterSet letterCharacterSet];
    NSMutableString *result = [NSMutableString stringWithCapacity:string.length];
    for (NSUInteger i = 0; i < string.length; i++) {
        unichar c = [string characterAtIndex:i];
        if ([letters characterIsMember:c]) {
            [result appendFormat:@"%C", c];
        }
    }
    return result;
}

static BOOL LCIsCommonPassword(NSString *password) {
    NSString *lower = [password lowercaseString];
    NSSet<NSString *> *common = LCCommonPasswords();
    NSString *leet = LCLeetDecoded(lower);
    NSArray<NSString *> *candidates = @[
        lower,
        LCStrippingTrailingNonLetters(lower),
        LCStrippingLeadingNonLetters(
            LCStrippingTrailingNonLetters(lower)),
        leet,
        LCStrippingTrailingNonLetters(leet),
        LCStrippingLeadingNonLetters(LCStrippingTrailingNonLetters(leet)),
        LCLeetDecoded(LCStrippingTrailingNonLetters(lower)),
        LCLettersOnly(lower),
        LCLettersOnly(leet),
    ];
    for (NSString *candidate in candidates) {
        if (candidate.length > 0 && [common containsObject:candidate]) {
            return YES;
        }
    }
    return NO;
}

static BOOL LCHasSequence(NSString *password) {
    NSString *lower = [password lowercaseString];
    // Alphanumeric ascending/descending runs (abcd, 1234, dcba, 9876).
    NSInteger runLength = 1;
    NSInteger direction = 0;
    for (NSUInteger i = 1; i < lower.length; i++) {
        unichar prev = [lower characterAtIndex:i - 1];
        unichar cur = [lower characterAtIndex:i];
        BOOL prevDigit = prev >= '0' && prev <= '9';
        BOOL curDigit = cur >= '0' && cur <= '9';
        BOOL prevLetter = prev >= 'a' && prev <= 'z';
        BOOL curLetter = cur >= 'a' && cur <= 'z';
        NSInteger diff = (NSInteger)cur - (NSInteger)prev;
        if (((prevDigit && curDigit) || (prevLetter && curLetter)) &&
            (diff == 1 || diff == -1)) {
            if (direction == diff) {
                runLength++;
            } else {
                direction = diff;
                runLength = 2;
            }
            if (runLength >= 4) {
                return YES;
            }
        } else {
            direction = 0;
            runLength = 1;
        }
    }
    // Keyboard runs (qwerty, asdf, zxcv, and reversed).
    NSArray<NSString *> *rows = @[
        @"qwertyuiop", @"poiuytrewq", @"asdfghjkl", @"lkjhgfdsa",
        @"zxcvbnm", @"mnbvcxz", @"1234567890", @"0987654321",
    ];
    if (lower.length >= 4) {
        for (NSUInteger i = 0; i + 4 <= lower.length; i++) {
            NSString *window = [lower substringWithRange:NSMakeRange(i, 4)];
            for (NSString *row in rows) {
                if ([row rangeOfString:window].location != NSNotFound) {
                    return YES;
                }
            }
        }
    }
    return NO;
}

static BOOL LCHasRepeat(NSString *password) {
    NSUInteger length = password.length;
    NSUInteger run = 1;
    for (NSUInteger i = 1; i < length; i++) {
        if ([password characterAtIndex:i] == [password characterAtIndex:i - 1]) {
            run++;
            if (run >= 4) {
                return YES;
            }
        } else {
            run = 1;
        }
    }
    // A short unit tiled to fill the password (abcabcabcabc,
    // Tr7!qmzXTr7!qmzX) carries only the unit's entropy.
    if (length >= 12) {
        for (NSUInteger unit = 1; unit <= length / 2; unit++) {
            BOOL tiled = YES;
            for (NSUInteger i = unit; i < length; i++) {
                if ([password characterAtIndex:i] !=
                    [password characterAtIndex:i % unit]) {
                    tiled = NO;
                    break;
                }
            }
            if (tiled) {
                return YES;
            }
        }
    }
    return NO;
}

LCUpdaterSyncPasswordAssessment *LCUpdaterSyncAssessPassword(NSString *_Nullable password) {
    LCUpdaterSyncPasswordAssessment *assessment =
        [[LCUpdaterSyncPasswordAssessment alloc] initInternal];
    if (![password isKindOfClass:[NSString class]] || password.length == 0) {
        assessment.score = 0;
        assessment.issues = LCUpdaterSyncPasswordIssueTooShort;
        assessment.issueCodes = @[ @"tooShort" ];
        assessment.acceptable = NO;
        return assessment;
    }

    // Assess the canonical form that derivation will use:
    // composed and decomposed spellings of one password must
    // score (and length-check) identically on every device.
    password = LCUpdaterSyncNormalizedPassword(password);
    if (!password) {
        assessment.score = 0;
        assessment.issues = LCUpdaterSyncPasswordIssueInvalidCharacters;
        assessment.issueCodes = @[ @"invalidCharacters" ];
        assessment.acceptable = NO;
        return assessment;
    }
    // An unpaired surrogate has no UTF-8 form and can never
    // derive a key; reject it up front instead of letting
    // the substring/append scans below split surrogate pairs
    // or assessing a password encryption would refuse.
    if (![password dataUsingEncoding:NSUTF8StringEncoding]) {
        assessment.score = 0;
        assessment.issues = LCUpdaterSyncPasswordIssueInvalidCharacters;
        assessment.issueCodes = @[ @"invalidCharacters" ];
        assessment.acceptable = NO;
        return assessment;
    }
    if (password.length > kSyncCryptoMaxPasswordCharacters) {
        // Reject before the O(n^2) repeat scan and set building:
        // a pasted megabyte must not stall the strength readout.
        assessment.score = 0;
        assessment.issues = LCUpdaterSyncPasswordIssueTooLong;
        assessment.issueCodes = @[ @"tooLong" ];
        assessment.acceptable = NO;
        return assessment;
    }
    // Length in grapheme clusters, not UTF-16 units: eight
    // emoji are 16 unichars but eight characters of entropy,
    // and a ZWJ family sequence is one character however many
    // scalars it joins. Counting unichars let both clear the
    // 16-character class exemption at a fraction of the
    // intended strength.
    __block NSUInteger length = 0;
    [password enumerateSubstringsInRange:NSMakeRange(0, password.length)
                                 options:
                                     NSStringEnumerationByComposedCharacterSequences
                              usingBlock:^(NSString *substring,
                                           NSRange substringRange,
                                           NSRange enclosingRange,
                                           BOOL *stop) {
                                  (void)substring;
                                  (void)substringRange;
                                  (void)enclosingRange;
                                  (void)stop;
                                  length++;
                              }];
    BOOL hasLower = NO, hasUpper = NO, hasDigit = NO, hasSymbol = NO;
    NSCharacterSet *lowerSet = [NSCharacterSet lowercaseLetterCharacterSet];
    NSCharacterSet *upperSet = [NSCharacterSet uppercaseLetterCharacterSet];
    NSCharacterSet *digitSet = [NSCharacterSet decimalDigitCharacterSet];
    NSMutableCharacterSet *symbolSet =
        [[NSCharacterSet punctuationCharacterSet] mutableCopy];
    [symbolSet formUnionWithCharacterSet:[NSCharacterSet symbolCharacterSet]];
    NSMutableSet<NSString *> *unique = [NSMutableSet set];
    [password enumerateSubstringsInRange:NSMakeRange(0, password.length)
                                 options:
                                     NSStringEnumerationByComposedCharacterSequences
                              usingBlock:^(NSString *substring,
                                           NSRange substringRange,
                                           NSRange enclosingRange,
                                           BOOL *stop) {
                                  (void)substringRange;
                                  (void)enclosingRange;
                                  (void)stop;
                                  [unique addObject:substring];
                              }];
    for (NSUInteger i = 0; i < password.length; i++) {
        unichar c = [password characterAtIndex:i];
        if ([lowerSet characterIsMember:c]) {
            hasLower = YES;
        } else if ([upperSet characterIsMember:c]) {
            hasUpper = YES;
        } else if ([digitSet characterIsMember:c]) {
            hasDigit = YES;
        } else if ([symbolSet characterIsMember:c]) {
            hasSymbol = YES;
        }
    }
    NSUInteger classes = (hasLower ? 1 : 0) + (hasUpper ? 1 : 0) +
                         (hasDigit ? 1 : 0) + (hasSymbol ? 1 : 0);
    BOOL pureDigits = hasDigit && !hasLower && !hasUpper && !hasSymbol &&
                      unique.count > 0;
    // Pure digits means every character is a digit, not just the
    // only class present (spaces would otherwise slip through).
    if (pureDigits) {
        for (NSUInteger i = 0; i < password.length; i++) {
            if (![digitSet characterIsMember:[password characterAtIndex:i]]) {
                pureDigits = NO;
                break;
            }
        }
    }

    LCUpdaterSyncPasswordIssue issues = LCUpdaterSyncPasswordIssueNone;
    NSMutableArray<NSString *> *codes = [NSMutableArray array];
    if (length < 12) {
        issues |= LCUpdaterSyncPasswordIssueTooShort;
        [codes addObject:@"tooShort"];
    } else if (length < 16 && classes < 3) {
        issues |= LCUpdaterSyncPasswordIssueInsufficientClasses;
        [codes addObject:@"insufficientClasses"];
    }
    if (pureDigits) {
        issues |= LCUpdaterSyncPasswordIssuePureDigits;
        [codes addObject:@"pureDigits"];
    }
    if (LCHasSequence(password)) {
        issues |= LCUpdaterSyncPasswordIssueSequence;
        [codes addObject:@"sequence"];
    }
    if (LCHasRepeat(password)) {
        issues |= LCUpdaterSyncPasswordIssueRepeated;
        [codes addObject:@"repeated"];
    }
    if (LCIsCommonPassword(password)) {
        issues |= LCUpdaterSyncPasswordIssueCommonPassword;
        [codes addObject:@"commonPassword"];
    }
    if (password.length > kSyncCryptoMaxPasswordCharacters) {
        issues |= LCUpdaterSyncPasswordIssueTooLong;
        [codes addObject:@"tooLong"];
    }

    BOOL lengthAndClassesOK = (length >= 16) || (length >= 12 && classes >= 3);
    BOOL acceptable = lengthAndClassesOK &&
                      !(issues & (LCUpdaterSyncPasswordIssuePureDigits |
                                  LCUpdaterSyncPasswordIssueSequence |
                                  LCUpdaterSyncPasswordIssueRepeated |
                                  LCUpdaterSyncPasswordIssueCommonPassword |
                                  LCUpdaterSyncPasswordIssueTooLong));

    NSInteger score = (NSInteger)MIN(length, 24) * 2 + (NSInteger)classes * 8;
    score += (NSInteger)lround(10.0 * (double)unique.count / (double)length);
    if (length >= 16) {
        score += 10;
    }
    if (issues & LCUpdaterSyncPasswordIssueTooShort) {
        score -= 20;
    }
    if (issues & LCUpdaterSyncPasswordIssueInsufficientClasses) {
        score -= 10;
    }
    if (issues & LCUpdaterSyncPasswordIssuePureDigits) {
        score -= 25;
    }
    if (issues & LCUpdaterSyncPasswordIssueSequence) {
        score -= 15;
    }
    if (issues & LCUpdaterSyncPasswordIssueRepeated) {
        score -= 15;
    }
    if (issues & LCUpdaterSyncPasswordIssueCommonPassword) {
        score -= 40;
    }
    score = MAX(0, MIN(100, score));
    // Keep the score consistent with the accept/reject decision so
    // a UI meter never shows green for a rejected password.
    score = acceptable ? MAX(score, 50) : MIN(score, 49);

    assessment.score = score;
    assessment.issues = issues;
    assessment.issueCodes = [codes copy];
    assessment.acceptable = acceptable;
    return assessment;
}

#pragma mark - Envelope

typedef struct {
    NSUInteger iterations;
    long long updatedAt;
} LCEnvelopeScalars;

static BOOL LCParseEnvelope(NSDictionary<NSString *, id> *_Nullable envelope,
                            LCEnvelopeScalars *scalars, NSData *_Nullable *_Nullable salt,
                            NSData *_Nullable *_Nullable iv,
                            NSData *_Nullable *_Nullable ciphertext,
                            NSData *_Nullable *_Nullable mac,
                            NSString *_Nullable *_Nullable device,
                            NSError *_Nullable *_Nullable error) {
    if (![envelope isKindOfClass:[NSDictionary class]]) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorInvalidEnvelope,
                   @"Sync envelope is not a dictionary.");
        return NO;
    }
    NSSet<NSString *> *expected = [NSSet setWithArray:@[
        @"v", @"kdf", @"iter", @"salt", @"iv", @"data", @"mac", @"updatedAt", @"device",
    ]];
    if (![[NSSet setWithArray:envelope.allKeys] isEqualToSet:expected]) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorInvalidEnvelope,
                   @"Sync envelope has missing or unexpected fields.");
        return NO;
    }
    long long version = 0;
    if (!LCIntegerValue(envelope[@"v"], -1000000, 1000000, &version)) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorInvalidEnvelope,
                   @"Sync envelope version is invalid.");
        return NO;
    }
    if (version != LCUpdaterSyncEnvelopeVersion) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorUnsupportedVersion,
                   @"Unsupported sync envelope version.");
        return NO;
    }
    if (![envelope[@"kdf"] isEqual:kSyncCryptoKDFName]) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorInvalidEnvelope,
                   @"Sync envelope KDF is invalid.");
        return NO;
    }
    long long iterations = 0;
    if (!LCIntegerValue(envelope[@"iter"], 0, 100000000LL, &iterations)) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorInvalidEnvelope,
                   @"Sync envelope iteration count is invalid.");
        return NO;
    }
    if (iterations < (long long)LCUpdaterSyncMinPBKDF2Iterations ||
        iterations > (long long)LCUpdaterSyncMaxPBKDF2Iterations) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorInvalidIterations,
                   @"Sync envelope iteration count is out of range.");
        return NO;
    }
    long long updatedAt = 0;
    if (!LCIntegerValue(envelope[@"updatedAt"], 0, kSyncCryptoMaxUpdatedAt, &updatedAt)) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorInvalidEnvelope,
                   @"Sync envelope timestamp is invalid.");
        return NO;
    }
    if (!LCIsValidDevice(envelope[@"device"])) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorInvalidEnvelope,
                   @"Sync envelope device is invalid.");
        return NO;
    }
    NSData *parsedSalt = LCStrictBase64Decode(envelope[@"salt"], kSyncCryptoSaltLength);
    NSData *parsedIV = LCStrictBase64Decode(envelope[@"iv"], kSyncCryptoIVLength);
    NSData *parsedMAC = LCStrictBase64Decode(envelope[@"mac"], kSyncCryptoMACLength);
    NSData *parsedData = LCStrictBase64Decode(
        envelope[@"data"], LCUpdaterSyncMaxPlaintextLength + kCCBlockSizeAES128);
    if (parsedSalt.length != kSyncCryptoSaltLength || parsedIV.length != kSyncCryptoIVLength ||
        parsedMAC.length != kSyncCryptoMACLength || parsedData.length == 0 ||
        parsedData.length % kCCBlockSizeAES128 != 0) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorInvalidEnvelope,
                   @"Sync envelope fields have invalid lengths.");
        return NO;
    }
    if (scalars) {
        scalars->iterations = (NSUInteger)iterations;
        scalars->updatedAt = updatedAt;
    }
    if (salt) {
        *salt = parsedSalt;
    }
    if (iv) {
        *iv = parsedIV;
    }
    if (ciphertext) {
        *ciphertext = parsedData;
    }
    if (mac) {
        *mac = parsedMAC;
    }
    if (device) {
        *device = envelope[@"device"];
    }
    return YES;
}

BOOL LCUpdaterSyncValidateEnvelope(NSDictionary<NSString *, id> *_Nullable envelope,
                                   NSError *_Nullable *_Nullable error) {
    return LCParseEnvelope(envelope, NULL, NULL, NULL, NULL, NULL, NULL, error);
}

/// Shared envelope writer for the password and key-based APIs.
/// Validates everything except password strength (the password API
/// checks that before deriving); only the IV is generated here, so
/// the key-based API can reuse its derivation salt across pushes.
static NSDictionary<NSString *, id> *_Nullable LCEncryptWithKeyData(
    NSData *plaintext, NSData *keyData, NSData *salt, NSUInteger iterations,
    NSString *device, NSDate *updatedAt, NSError *_Nullable *_Nullable error) {
    if (![plaintext isKindOfClass:[NSData class]] ||
        ![keyData isKindOfClass:[NSData class]] ||
        ![salt isKindOfClass:[NSData class]] ||
        ![updatedAt isKindOfClass:[NSDate class]]) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorInvalidArgument,
                   @"Sync encryption arguments are invalid.");
        return nil;
    }
    if (plaintext.length > LCUpdaterSyncMaxPlaintextLength) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorPayloadTooLarge,
                   @"Sync payload is too large.");
        return nil;
    }
    if (keyData.length != kSyncCryptoKeyLength * 2 || salt.length != kSyncCryptoSaltLength) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorInvalidArgument,
                   @"Sync key material is invalid.");
        return nil;
    }
    if (iterations < LCUpdaterSyncMinPBKDF2Iterations ||
        iterations > LCUpdaterSyncMaxPBKDF2Iterations) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorInvalidIterations,
                   @"Sync iteration count is out of range.");
        return nil;
    }
    if (!LCIsValidDevice(device)) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorInvalidArgument,
                   @"Sync device name is invalid.");
        return nil;
    }
    double epoch = [updatedAt timeIntervalSince1970];
    if (!isfinite(epoch) || epoch < 0 || epoch > (double)kSyncCryptoMaxUpdatedAt) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorInvalidArgument,
                   @"Sync timestamp is invalid.");
        return nil;
    }
    NSMutableData *iv = [NSMutableData dataWithLength:kSyncCryptoIVLength];
    if (CCRandomGenerateBytes(iv.mutableBytes, iv.length) != kCCSuccess) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorCryptoFailure,
                   @"Sync random generation failed.");
        return nil;
    }
    NSMutableData *encryptionKey = [NSMutableData data];
    NSMutableData *macKey = [NSMutableData data];
    if (!LCSplitKeyData(keyData, encryptionKey, macKey)) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorInvalidArgument,
                   @"Sync key material is invalid.");
        return nil;
    }
    NSData *ciphertext = LCCrypt(kCCEncrypt, encryptionKey, iv, plaintext);
    LCWipe(encryptionKey.mutableBytes, encryptionKey.length);
    if (!ciphertext) {
        LCWipe(macKey.mutableBytes, macKey.length);
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorCryptoFailure,
                   @"Sync encryption failed.");
        return nil;
    }
    long long updatedAtSeconds = (long long)epoch;
    NSData *mac = LCHMACSHA256(
        macKey, LCMACInput(iterations, salt, iv, updatedAtSeconds, device, ciphertext));
    LCWipe(macKey.mutableBytes, macKey.length);

    return @{
        @"v" : @(LCUpdaterSyncEnvelopeVersion),
        @"kdf" : kSyncCryptoKDFName,
        @"iter" : @(iterations),
        @"salt" : [salt base64EncodedStringWithOptions:0],
        @"iv" : [iv base64EncodedStringWithOptions:0],
        @"data" : [ciphertext base64EncodedStringWithOptions:0],
        @"mac" : [mac base64EncodedStringWithOptions:0],
        @"updatedAt" : @(updatedAtSeconds),
        @"device" : device,
    };
}

/// Shared envelope reader. The envelope must carry exactly the
/// salt/iterations the key was derived under; a re-keyed envelope
/// fails as AuthenticationFailed, indistinguishable from a wrong
/// password.
static NSData *_Nullable LCDecryptWithKeyData(
    NSDictionary<NSString *, id> *envelope, NSData *keyData, NSData *salt,
    NSUInteger iterations, NSError *_Nullable *_Nullable error) {
    if (![keyData isKindOfClass:[NSData class]] ||
        ![salt isKindOfClass:[NSData class]] ||
        keyData.length != kSyncCryptoKeyLength * 2 || salt.length != kSyncCryptoSaltLength) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorInvalidArgument,
                   @"Sync key material is invalid.");
        return nil;
    }
    if (iterations < LCUpdaterSyncMinPBKDF2Iterations ||
        iterations > LCUpdaterSyncMaxPBKDF2Iterations) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorInvalidIterations,
                   @"Sync iteration count is out of range.");
        return nil;
    }
    LCEnvelopeScalars scalars;
    NSData *envelopeSalt = nil;
    NSData *iv = nil;
    NSData *ciphertext = nil;
    NSData *mac = nil;
    NSString *device = nil;
    if (!LCParseEnvelope(envelope, &scalars, &envelopeSalt, &iv, &ciphertext, &mac,
                         &device, error)) {
        return nil;
    }
    if (scalars.iterations != iterations ||
        !LCConstantTimeEqual(envelopeSalt, salt)) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorAuthenticationFailed,
                   @"Sync password is wrong or the envelope was tampered with.");
        return nil;
    }
    NSMutableData *encryptionKey = [NSMutableData data];
    NSMutableData *macKey = [NSMutableData data];
    if (!LCSplitKeyData(keyData, encryptionKey, macKey)) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorInvalidArgument,
                   @"Sync key material is invalid.");
        return nil;
    }
    NSData *expectedMAC = LCHMACSHA256(
        macKey, LCMACInput(scalars.iterations, envelopeSalt, iv, scalars.updatedAt,
                           device, ciphertext));
    LCWipe(macKey.mutableBytes, macKey.length);
    // Encrypt-then-MAC: verify first, in constant time, and never
    // decrypt unauthenticated ciphertext.
    if (!LCConstantTimeEqual(expectedMAC, mac)) {
        LCWipe(encryptionKey.mutableBytes, encryptionKey.length);
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorAuthenticationFailed,
                   @"Sync password is wrong or the envelope was tampered with.");
        return nil;
    }
    NSData *plaintext = LCCrypt(kCCDecrypt, encryptionKey, iv, ciphertext);
    LCWipe(encryptionKey.mutableBytes, encryptionKey.length);
    if (!plaintext) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorCryptoFailure,
                   @"Sync decryption failed.");
        return nil;
    }
    if (plaintext.length > LCUpdaterSyncMaxPlaintextLength) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorPayloadTooLarge,
                   @"Sync payload is too large.");
        return nil;
    }
    return plaintext;
}

static NSData *_Nullable LCDeriveKeyDataPublic(NSString *password, NSData *salt,
                                               NSUInteger iterations,
                                               NSError *_Nullable *_Nullable error) {
    if (![password isKindOfClass:[NSString class]] || password.length == 0 ||
        password.length > kSyncCryptoMaxPasswordCharacters ||
        ![salt isKindOfClass:[NSData class]] || salt.length != kSyncCryptoSaltLength) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorInvalidArgument,
                   @"Sync key derivation arguments are invalid.");
        return nil;
    }
    if (iterations < LCUpdaterSyncMinPBKDF2Iterations ||
        iterations > LCUpdaterSyncMaxPBKDF2Iterations) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorInvalidIterations,
                   @"Sync iteration count is out of range.");
        return nil;
    }
    NSMutableData *derived = LCDeriveKeyDataInternal(password, salt, iterations);
    if (!derived) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorCryptoFailure,
                   @"Sync key derivation failed.");
        return nil;
    }
    NSData *keyData = [derived copy];
    LCWipe(derived.mutableBytes, derived.length);
    return keyData;
}

NSData *_Nullable LCUpdaterSyncDeriveKeyData(NSString *password, NSData *salt,
                                             NSUInteger iterations,
                                             NSError *_Nullable *_Nullable error) {
    NSString *normalized = LCUpdaterSyncNormalizedPassword(password);
    if (!normalized) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorInvalidArgument,
                   @"Sync key derivation arguments are invalid.");
        return nil;
    }
    return LCDeriveKeyDataPublic(normalized, salt, iterations, error);
}

NSData *_Nullable LCUpdaterSyncDeriveKeyDataExact(NSString *password, NSData *salt,
                                                  NSUInteger iterations,
                                                  NSError *_Nullable *_Nullable error) {
    return LCDeriveKeyDataPublic(password, salt, iterations, error);
}

NSDictionary<NSString *, id> *_Nullable LCUpdaterSyncEncryptDataWithKeyData(
    NSData *plaintext, NSData *keyData, NSData *salt, NSUInteger iterations,
    NSString *device, NSDate *updatedAt, NSError *_Nullable *_Nullable error) {
    return LCEncryptWithKeyData(plaintext, keyData, salt, iterations, device,
                                updatedAt, error);
}

NSData *_Nullable LCUpdaterSyncDecryptEnvelopeWithKeyData(
    NSDictionary<NSString *, id> *envelope, NSData *keyData, NSData *salt,
    NSUInteger iterations, NSError *_Nullable *_Nullable error) {
    return LCDecryptWithKeyData(envelope, keyData, salt, iterations, error);
}

NSDictionary<NSString *, id> *_Nullable LCUpdaterSyncEncryptDataWithIterations(
    NSData *plaintext, NSString *password, NSString *device, NSDate *updatedAt,
    NSUInteger iterations, NSError *_Nullable *_Nullable error) {
    if (![plaintext isKindOfClass:[NSData class]] ||
        ![password isKindOfClass:[NSString class]] ||
        ![updatedAt isKindOfClass:[NSDate class]]) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorInvalidArgument,
                   @"Sync encryption arguments are invalid.");
        return nil;
    }
    if (plaintext.length > LCUpdaterSyncMaxPlaintextLength) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorPayloadTooLarge,
                   @"Sync payload is too large.");
        return nil;
    }
    if (iterations < LCUpdaterSyncMinPBKDF2Iterations ||
        iterations > LCUpdaterSyncMaxPBKDF2Iterations) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorInvalidIterations,
                   @"Sync iteration count is out of range.");
        return nil;
    }
    if (!LCIsValidDevice(device)) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorInvalidArgument,
                   @"Sync device name is invalid.");
        return nil;
    }
    double epoch = [updatedAt timeIntervalSince1970];
    if (!isfinite(epoch) || epoch < 0 || epoch > (double)kSyncCryptoMaxUpdatedAt) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorInvalidArgument,
                   @"Sync timestamp is invalid.");
        return nil;
    }
    password = LCUpdaterSyncNormalizedPassword(password);
    if (!password || password.length > kSyncCryptoMaxPasswordCharacters) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorInvalidArgument,
                   @"Sync password is too long.");
        return nil;
    }
    LCUpdaterSyncPasswordAssessment *assessment = LCUpdaterSyncAssessPassword(password);
    if (!assessment.isAcceptable) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorWeakPassword,
                   [NSString stringWithFormat:@"Sync password is too weak (%@).",
                                              [assessment.issueCodes
                                                  componentsJoinedByString:@", "]]);
        return nil;
    }

    NSMutableData *salt = [NSMutableData dataWithLength:kSyncCryptoSaltLength];
    if (CCRandomGenerateBytes(salt.mutableBytes, salt.length) != kCCSuccess) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorCryptoFailure,
                   @"Sync random generation failed.");
        return nil;
    }
    NSMutableData *keyData = LCDeriveKeyDataInternal(password, salt, iterations);
    if (!keyData) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorCryptoFailure,
                   @"Sync key derivation failed.");
        return nil;
    }
    NSDictionary<NSString *, id> *envelope = LCEncryptWithKeyData(
        plaintext, keyData, salt, iterations, device, updatedAt, error);
    LCWipe(keyData.mutableBytes, keyData.length);
    return envelope;
}

NSDictionary<NSString *, id> *_Nullable LCUpdaterSyncEncryptData(
    NSData *plaintext, NSString *password, NSString *device, NSDate *updatedAt,
    NSError *_Nullable *_Nullable error) {
    return LCUpdaterSyncEncryptDataWithIterations(
        plaintext, password, device, updatedAt,
        LCUpdaterSyncDefaultPBKDF2Iterations, error);
}

NSData *_Nullable LCUpdaterSyncDecryptEnvelope(NSDictionary<NSString *, id> *envelope,
                                               NSString *password,
                                               NSError *_Nullable *_Nullable error) {
    // Raw length may exceed the cap only through decomposed
    // spellings that normalize under it; bound the raw input
    // anyway so normalization never scans a pasted megabyte.
    if (![password isKindOfClass:[NSString class]] || password.length == 0 ||
        password.length > 4 * kSyncCryptoMaxPasswordCharacters) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorInvalidArgument,
                   @"Sync password is invalid.");
        return nil;
    }
    LCEnvelopeScalars scalars;
    NSData *salt = nil;
    if (!LCParseEnvelope(envelope, &scalars, &salt, NULL, NULL, NULL, NULL, error)) {
        return nil;
    }
    NSString *normalized = LCUpdaterSyncNormalizedPassword(password);
    if (!normalized ||
        normalized.length > kSyncCryptoMaxPasswordCharacters) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorInvalidArgument,
                   @"Sync password is invalid.");
        return nil;
    }
    NSMutableData *keyData =
        LCDeriveKeyDataInternal(normalized, salt, scalars.iterations);
    if (!keyData) {
        LCSyncCryptoSetError(error, LCUpdaterSyncCryptoErrorCryptoFailure,
                   @"Sync key derivation failed.");
        return nil;
    }
    NSData *plaintext = LCDecryptWithKeyData(envelope, keyData, salt,
                                             scalars.iterations, error);
    LCWipe(keyData.mutableBytes, keyData.length);
    if (!plaintext && ![normalized isEqualToString:password] &&
        password.length <= kSyncCryptoMaxPasswordCharacters) {
        // Envelope written before normalization under the exact
        // (decomposed) spelling: try it before giving up, so
        // normalization never locks out an existing copy.
        NSMutableData *exactKey =
            LCDeriveKeyDataInternal(password, salt, scalars.iterations);
        if (exactKey) {
            plaintext = LCDecryptWithKeyData(envelope, exactKey, salt,
                                             scalars.iterations, error);
            LCWipe(exactKey.mutableBytes, exactKey.length);
        }
    }
    return plaintext;
}
