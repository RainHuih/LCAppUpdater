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
    // Packed as one newline-delimited C string (split once):
    // the @[...] literal form cost ~50 KB of CFString structs
    // and array-init code for the same 1111 entries.
    static NSSet<NSString *> *cached;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        static const char packed[] =
        "123456\n123456789\n12345678\n12345\n1234567\n1234567890\n111111\n123123\n1234\npassword\npassword1\n"
        "password123\nqwerty\nqwerty123\nqwertyuiop\nabc123\nabcd1234\n1q2w3e4r\n1q2w3e\nqazwsx\nzxcvbnm\n"
        "asdfghjkl\niloveyou\nmonkey\ndragon\nfootball\nbaseball\nsunshine\nmaster\nshadow\nsuperman\n"
        "batman\nmichael\njennifer\njordan\nhunter\ncharlie\nthomas\ndaniel\njessica\npepper\n123456a\n"
        "a123456\naa123456\nadmin\nadmin123\nadministrator\nroot\nwelcome\nwelcome1\nwelcome123\nlogin\n"
        "passw0rd\np@ssw0rd\nletmein\nprincess\nsolo\nstarwars\nfreedom\nwhatever\ntrustno1\nkiller\n"
        "computer\ninternet\nsamsung\nkorean\nnaruto\nlol123\npassword1234\nchangeme\nsecret\nsecret123\n"
        "default\nguest\nuser\ntest\ntest123\ndemo\nabcd\naaaaaa\n000000\n654321\n987654321\n87654321\n"
        "112233\n121212\n123321\n666666\n7777777\n88888888\n999999\nwoaini\nwoaini1314\n5201314\n1314520\n"
        "q123456\nqq123456\na12345\n123qwe\nqwe123\nqweasd\nasdf1234\nzxcv1234\nmaggie\nginger\nmarlboro\n"
        "diamond\ngolden\nsilver\nbronze\nhappy\nhappy123\nsummer\nwinter\nspring\nautumn\nflower\npurple\n"
        "orange\nbanana\napple123\nsoccer\nhockey\ntennis\nguitar\npiano123\nmusic123\nhello123\nhello\n"
        "world123\ngoogle\nfacebook\ntwitter\ninstagram\nyoutube\napple\nsamsung123\niphone\nandroid\n"
        "pokemon\nminecraft\nfortnite\nroblox\nnaruto123\nlol\nlove123\nlovely\nangel\nangela\nbaby123\n"
        "sweetie\nqwerty12345\nzxcvbn\nasdf\nqazwsxedc\n123qweasd\na1234567\nabc1234\nabcd12345\naaa111\n"
        "111222\n11223344\n12344321\n102030\n1122334455\n123654\n147258\n159753\n123789\n456789\n789456\n"
        "741852\n963852\n520520\n131313\n12121212\n12341234\npassword2\npassword12\npass123\npass1234\n"
        "passw0rd1\np@ssword\np@ssw0rd123\nchangeme123\nwelcome1234\nadmin1234\nadministrator1\nroot123\n"
        "toor\nguest123\nuser123\ntest1234\ndemo123\nsample\nexample\nsecret1\nsecret12\nmysecret\n"
        "topsecret\ns3cret\nletmein123\nopen123\nsesame\nopensesame\nmagic\ndragon123\nmonkey123\ntiger\n"
        "tiger123\nlion\nbear\nwolf\neagle\nfalcon\nshark\nsnake\npanther\njaguar\ncobra\nviper\nphoenix\n"
        "wizard\nwarrior\nknight\nhunter123\nkiller123\nghost\nshadow123\ndarkness\nmidnight\nsunshine123\n"
        "rainbow\nbutterfly\nflower123\nrose\ntulip\ndaisy\nlily\njasmine\nviolet\npurple123\npink\nblue123\n"
        "green\nyellow\nblack\nwhite\ngolden123\nsilver123\ndiamond123\ncrystal\nemerald\nruby\nsapphire\n"
        "football123\nbaseball123\nbasketball\nhockey123\ntennis123\ngolf\ngolf123\nfishing\nhunting\n"
        "racing\nnascar\nyankees\nlakers\ncowboys\npatriots\nsteelers\npackers\nbroncos\nraiders\n"
        "superman123\nbatman123\nspiderman\nironman\nhulk\nthor\navengers\nstarwars123\njedi\nvader\nyoda\n"
        "harrypotter\nhogwarts\ngandalf\nfrodo\nmatrix\nterminator\nrobocop\npredator\nalien\navatar\n"
        "michael123\njennifer123\njessica123\nashley\namanda\nnicole\nmichelle\nkimberly\nelizabeth\n"
        "rebecca\nsamantha\nstephanie\nchristina\ndanielle\nrachel\nlauren\nmegan\nbrittany\namber\n"
        "crystal123\nandrew\njoshua\nmatthew\nnicholas\njonathan\nchristopher\nanthony\nwilliam\nrichard\n"
        "charles\njoseph\nthomas123\ndonald\ngeorge\nkenneth\nsteven\nedward\nbrian\nronald\nkevin\njason\n"
        "jeffrey\nryan\njacob\ngary\neric\nstephen\njonathan123\nlarry\njustin\nscott\nbrandon\nbenjamin\n"
        "samuel\ngregory\nalexander\npatrick\nfrank\nraymond\njack\ndennis\njerry\ntyler\naaron\njose\nadam\n"
        "nathan\nhenry\ndouglas\nzachary\nkyle\nnoah\nethan\njeremy\nwalter\nchristian\nkeith\nroger\nterry\n"
        "austin\nsean\ngerald\ncarl\nharold\njordan123\nbryan\nbilly\nbruce\ngabriel\nlogan\nalan\njuan\n"
        "albert\nwillie\nphilip\narthur\nlawrence\ndylan\njesse\njordan23\nmickey\nminnie\ndonald123\ngoofy\n"
        "scooby\npokemon123\npikachu\ncharizard\nmario\nluigi\nzelda\nsonic\nminecraft123\nfortnite123\n"
        "roblox123\ngamer\ngaming\nplayer\nwinner\nchampion\nlegend\nmaster123\nking\nqueen\nprince\n"
        "princess123\nroyal\ncrown\nthrone\ncomputer123\ninternet123\ngoogle123\nyahoo\nhotmail\ngmail\n"
        "outlook\nfacebook123\ntwitter123\ninstagram123\nyoutube123\nnetflix\nspotify\namazon\nmicrosoft\n"
        "apple1234\niphone123\nandroid123\nsamsung1234\nhuawei\nxiaomi\noppo\nvivo\nlenovo\ndell\nsummer123\n"
        "winter123\nspring123\nautumn123\nfall\njanuary\nfebruary\nmarch\napril\nmay123\njune\njuly\naugust\n"
        "september\noctober\nnovember\ndecember\nmonday\ntuesday\nwednesday\nthursday\nfriday\nsaturday\n"
        "sunday\nhappy1234\nsmile\nsmiley\nlaugh\nfunny\ncrazy\ncool123\nawesome\namazing\nbeautiful\n"
        "pretty\nsexy\nhot123\nlove\nloveme\niloveyou123\nsweet\nsweet123\nhoney\ndarling\nbaby\nbabygirl\n"
        "cutie\nangel123\ndevil\ndemon\nhell\nheaven\ngod123\njesus\nchrist\nbible\nchurch\nfaith\nhope\n"
        "grace\nmercy\nblessed\nspirit\nsoul\nheart\nforever\nalways\nnever\ndream\ndreamer\nwish\nstar\n"
        "moon\nsun123\nearth\nmars\nvenus\njupiter\ngalaxy\ncosmos\nuniverse\nplanet\nocean\nsea\nriver\n"
        "lake\nmountain\nforest\nisland\nbeach\nsunset\nsunrise\nthunder\nlightning\nstorm\nrain123\nsnow\n"
        "snow123\nfire123\nflame\nblaze\ninferno\nphoenix123\ndragonfly\nfirefly\nbutter\nchocolate\ncoffee\n"
        "coffee123\ntea123\nbeer\nwine\nwhiskey\nvodka\npizza\nburger\ncookie\ncandy\nsugar\nhoney123\n"
        "peanut\nbanana123\norange123\nstrawberry\ncherry\npeach\nmango\nlemon\nmelon\ngrape\nkiwi\npanda\n"
        "koala\ntiger1234\nelephant\ngiraffe\nzebra\nhorse\ndog123\ncat123\npuppy\nkitty\nrabbit\nbunny\n"
        "turtle\nfish123\nshark123\nwhale\ndolphin\npenguin\nowl123\nfox123\ndeer\nmoose\nbuffalo\n"
        "woaini123\n5201314520\n1314521\n5211314\n7758258\n123456789a\na123456789\naa123123\nabc123456\n"
        "q1234567\nqq123123\nwoaini520\nxiaomi123\nhuawei123\ntaobao\nweixin\nalipay\nbaidu\ntencent\n"
        "wang123\nli123456\nzhang123\nliu123\nchen123\nyang123\nhuang123\nzhou123\nwu123456\nxu123456\n"
        "sun123456\nlondon\nparis\ntokyo\nberlin\nmadrid\nrome\nvienna\nprague\nwarsaw\nbudapest\nathens\n"
        "dublin\nlisbon\noslo\nstockholm\nhelsinki\ncopenhagen\namsterdam\nbrussels\nzurich\ngeneva\nmunich\n"
        "hamburg\ncologne\nfrankfurt\nstuttgart\ndresden\nleipzig\nhannover\nbremen\ndortmund\nessen\n"
        "newyork\nlosangeles\nchicago\nhouston\nphoenix\ndallas\naustin\nseattle\ndenver\nboston\nmiami\n"
        "atlanta\ndetroit\nportland\nlasvegas\nmemphis\nnashville\nbaltimore\nmilwaukee\nalbuquerque\n"
        "tucson\nfresno\nsacramento\nkansas\nomaha\ntulsa\narlington\ncleveland\nwichita\nbakersfield\n"
        "tampa\naurora\nanaheim\nriverside\nstockton\nlexington\nhenderson\nbeijing\nshanghai\nguangzhou\n"
        "shenzhen\nchengdu\nhangzhou\nwuhan\nxian\nnanjing\ntianjin\nchongqing\nsuzhou\nchangsha\nzhengzhou\n"
        "dongguan\nqingdao\nshenyang\nningbo\nkunming\ndalian\nxiamen\nhefei\nfoshan\nfuzhou\nharbin\njinan\n"
        "wenzhou\nchangchun\nshijiazhuang\ntaiyuan\nnanchang\nguiyang\nnanning\nlanzhou\nhaikou\nyinchuan\n"
        "xining\nhohhot\nlhasa\nurumqi\nhongkong\ntaipei\nmacau\nsingapore\nbangkok\njakarta\nmanila\nhanoi\n"
        "kualalumpur\nseoul\nosaka\nkyoto\nnagoya\nyokohama\nkobe\nfukuoka\nsapporo\nmumbai\ndelhi\n"
        "bangalore\nchennai\nkolkata\nhyderabad\npune\nahmedabad\njaipur\nlucknow\nkanpur\nnagpur\nindore\n"
        "bhopal\npatna\nvadodara\nghaziabad\nludhiana\nagra\nnashik\nfaridabad\nmeerut\nrajkot\nkalyan\n"
        "vasai\nvaranasi\nsrinagar\naurangabad\ndhanbad\namritsar\nallahabad\nranchi\nhowrah\ncoimbatore\n"
        "jabalpur\ngwalior\nvijayawada\njodhpur\nmadurai\nraipur\nkota\nguwahati\nchandigarh\nsolapur\n"
        "hubli\nmysore\ntiruchirappalli\nbareilly\naligarh\ntiruppur\ngurgaon\nmoradabad\njalandhar\n"
        "bhubaneswar\nsalem\nmira\nwarangal\nthiruvananthapuram\nguntur\nbhiwandi\nsaharanpur\ngorakhpur\n"
        "bikaner\namravati\nnoida\njamshedpur\nbhilai\ncuttack\nfirozabad\nkochi\nnellore\nbhavnagar\n"
        "dehradun\ndurgapur\nasansol\nrourkela\nnanded\nkolhapur\najmer\nakola\ngulbarga\njamnagar\nujjain\n"
        "loni\nsiliguri\njhansi\nulhasnagar\njammu\nsangli\nmangalore\nerode\nbelgaum\nambattur\n"
        "tirunelveli\nmalegaon\ngaya\njalgaon\nudaipur\nmaheshtala\ndurg\nkozhikode\nakola123\nkurnool\n"
        "rajahmundry\nbokaro\nsouth\nnorth\neast\nwest\ncentral\nupper\nlower\ngreat\nlittle\nbig123\nsmall\n"
        "large\nhuge\ntiny\ngiant\nmega\nsuper\nultra\nhyper\nturbo\npower\nforce\nenergy\nelectric\n"
        "thunder123\nlightning123\nstorm123\nrain\nsnowball\niceberg\nglacier\nvolcano\nearthquake\ntsunami\n"
        "hurricane\ntornado\ncyclone\ntyphoon\nmonsoon\navalanche\nwildfire\nflood\ndrought\ndesert\njungle\n"
        "savanna\ntundra\nglacier123\ncanyon\ncliff\nvalley\nplateau\npeninsula\nharbor\nlagoon\nwaterfall\n"
        "glacierbay\nmeadow\nprairie\nwoodland\nrainforest\nwetland\nmarsh\nswamp\nbog\noasis\ndune\nreef\n"
        "atoll\nfjord\nglade\ngrove\norchard\nvineyard\ngarden\npark123\nplaza\nsquare\navenue\nboulevard\n"
        "street\nroad123\nbridge\ntunnel\ntower\ncastle\npalace\ntemple\nchurch123\nmosque\nsynagogue\n"
        "cathedral\nchapel\nmonastery\nabbey\nfortress\ncitadel\nbastion\nstronghold\nkeep123\ndungeon\n"
        "labyrinth\nmaze123\npuzzle\nriddle\nenigma\nmystery\nsecret1234\nhidden\nlost123\nfound123\n"
        "treasure\ngold123\nsilver1234\nbronze123\ncopper\niron123\nsteel\ntitanium\nplatinum\ndiamond1234\n"
        "emerald123\nruby123\nsapphire123\ntopaz\nopal\npearl\njade\namber123\ncoral\nivory\nebony\n"
        "mahogany\nteak\ncedar\npine123\noak123\nmaple\nbirch\nwillow\nelm123\nash123\nbeech\nchestnut\n"
        "walnut\nhazel\nalder\npoplar\nsycamore\nmagnolia\ndogwood\nredwood\nsequoia\njuniper\ncypress\n"
        "fir123\nspruce\nhemlock\nlarch\nyew123\nholly\nmistletoe\nivy123\nfern123\nmoss123\nlichen\nalgae\n"
        "kelp\nbamboo\npalm123\ncactus\nagave\naloe123\nyucca\njoshua123\nsaguaro\nocotillo\nmesquite\n"
        "creosote\nsagebrush\ntumbleweed\nwildflower\nbluebonnet\npoppy\nsunflower\ndaisy123\ntulip123\n"
        "rose123\nlily123\niris123\nviolet123\npansy\npetunia\nmarigold\nzinnia\ncosmos123\naster\ndahlia\n"
        "chrysanthemum\nhydrangea\nazalea\nrhododendron\ncamellia\ngardenia\njasmine123\nlilac\nlavender\n"
        "rosemary\nthyme\nbasil123\noregano\nparsley\ncilantro\ndill123\nmint123\nsage123\ntarragon\nchive\n"
        "fennel\nanise\ncaraway\ncumin\ncoriander\nturmeric\nginger123\ncinnamon\nnutmeg\nclove\ncardamom\n"
        "saffron\nvanilla\ncocoa123\ncoffee1234\nespresso\nlatte\ncappuccino\nmocha\nmacchiato\namericano\n"
        "cortado\nflatwhite\naffogato\nristretto\nlungo\ndoppio\nconpanna";
        cached = [NSSet setWithArray:
            [@(packed) componentsSeparatedByString:@"\n"]];
    });
    return cached;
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
