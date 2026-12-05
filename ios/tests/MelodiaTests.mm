#import <XCTest/XCTest.h>
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#include <cmath>

typedef struct {
    BOOL enabled, protection;
    float lowCut, highCut, smoothing;
} SRAdvancedSettings;

@interface TrackSettings : NSObject
@property float speed, pitch, reverb, bass, eightDPeriod;
@property NSInteger reverbPreset;
@property BOOL eightDEnabled;
@property SRAdvancedSettings advanced;
@end

@interface AudioController : NSObject
- (void)apply:(TrackSettings *)settings;
@end

@interface LibraryVC : UIViewController
- (TrackSettings *)settingsFor:(NSURL *)url;
- (void)saveSettings:(TrackSettings *)settings forURL:(NSURL *)url;
@end

@interface PlayerVC : UIViewController
@property (nonatomic, strong) NSURL *trackURL;
@property (nonatomic, assign) LibraryVC *library;
@property (nonatomic, strong) AudioController *audio;
@property (nonatomic, strong) UIImageView *coverView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UIButton *playButton;
@property (nonatomic, strong) UIButton *advancedPreset;
@property (nonatomic, strong) NSDictionary<NSNumber *, UISlider *> *sliders;
@property (nonatomic, strong) NSTimer *progressTimer;
- (NSURL *)renderExportForURL:(NSURL *)url settings:(TrackSettings *)settings error:(NSError **)error;
@end

@interface MelodiaTests : XCTestCase
@end

@implementation MelodiaTests
- (NSURL *)fixtureWithChannels:(AVAudioChannelCount)channels {
    NSURL *url = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:
        [NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"wav"]];
    AVAudioFormat *format = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:channels];
    NSError *error = nil;
    AVAudioFile *file = [[AVAudioFile alloc] initForWriting:url settings:format.settings error:&error];
    XCTAssertNotNil(file, @"%@", error);
    AVAudioPCMBuffer *buffer = [[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:48000];
    buffer.frameLength = 48000;
    for (AVAudioChannelCount channel = 0; channel < channels; channel++) {
        float *samples = buffer.floatChannelData[channel];
        for (AVAudioFrameCount frame = 0; frame < buffer.frameLength; frame++) {
            if (frame >= 36000) { samples[frame] = 0; continue; }
            double t = frame / 48000.0;
            double envelope = fmin(1.0, fmin(frame, 35999 - frame) / 480.0);
            samples[frame] = envelope * (0.63 * sin(2 * M_PI * 82 * t) + 0.21 * sin(2 * M_PI * 910 * t)
                + 0.12 * sin(2 * M_PI * 8200 * t));
        }
    }
    XCTAssertTrue([file writeFromBuffer:buffer error:&error], @"%@", error);
    [file release]; [buffer release]; [format release];
    [self addTeardownBlock:^{ [NSFileManager.defaultManager removeItemAtURL:url error:nil]; }];
    return url;
}

- (NSDictionary *)measureExport:(NSURL *)url {
    if (!url) return @{};
    [self addTeardownBlock:^{ [NSFileManager.defaultManager removeItemAtURL:url.URLByDeletingLastPathComponent error:nil]; }];
    NSError *error = nil;
    AVAudioFile *file = [[AVAudioFile alloc] initForReading:url error:&error];
    XCTAssertNotNil(file, @"%@", error);
    XCTAssertEqual(file.processingFormat.channelCount, 2u);
    AVAudioPCMBuffer *buffer = [[AVAudioPCMBuffer alloc] initWithPCMFormat:file.processingFormat frameCapacity:4096];
    double peak = 0, tailEnergy = 0;
    uint64_t fullScale = 0;
    while (file.framePosition < file.length) {
        AVAudioFramePosition start = file.framePosition;
        if (![file readIntoBuffer:buffer error:&error] || !buffer.frameLength) break;
        for (AVAudioFrameCount frame = 0; frame < buffer.frameLength; frame++) {
            for (AVAudioChannelCount channel = 0; channel < 2; channel++) {
                double sample = buffer.floatChannelData[channel][frame];
                peak = fmax(peak, fabs(sample));
                if (fabs(sample) >= 0.9999) fullScale++;
                if (start + frame > 48000) tailEnergy += sample * sample;
            }
        }
    }
    XCTAssertNil(error);
    NSDictionary *result = @{@"frames":@(file.length), @"peak":@(peak), @"tail":@(tailEnergy), @"fullScale":@(fullScale)};
    [buffer release]; [file release];
    return result;
}

- (void)testWetProcessingAndOfflineRender {
    PlayerVC *player = [[[PlayerVC alloc] init] autorelease];
    TrackSettings *settings = [[[TrackSettings alloc] init] autorelease];
    settings.speed = 1;
    settings.reverb = 72;
    settings.bass = 12;
    settings.advanced = {YES, YES, 180, 6500, .35f};
    NSURL *source = [self fixtureWithChannels:1];
    NSError *error = nil;

    settings.reverbPreset = 9;
    NSURL *cathedralURL = [player renderExportForURL:source settings:settings error:&error];
    XCTAssertNotNil(cathedralURL, @"%@", error);
    NSDictionary *cathedral = [self measureExport:cathedralURL];
    XCTAssertGreaterThan([cathedral[@"peak"] doubleValue], 0.05);
    XCTAssertGreaterThan([cathedral[@"tail"] doubleValue], 0.01);
    XCTAssertEqual([cathedral[@"fullScale"] unsignedLongLongValue], 0u);

    settings.reverbPreset = 6;
    settings.eightDEnabled = YES;
    settings.eightDPeriod = 4;
    NSURL *plateURL = [player renderExportForURL:[self fixtureWithChannels:2] settings:settings error:&error];
    XCTAssertNotNil(plateURL, @"%@", error);
    NSDictionary *plate = [self measureExport:plateURL];
    XCTAssertGreaterThan([plate[@"peak"] doubleValue], 0.05);
    XCTAssertEqual([plate[@"fullScale"] unsignedLongLongValue], 0u);
    XCTAssertGreaterThan([cathedral[@"frames"] longLongValue], [plate[@"frames"] longLongValue]);

    settings.advanced = {NO, YES, 180, 6500, .35f};
    settings.reverb = 0;
    settings.eightDEnabled = NO;
    settings.bass = 0;
    NSURL *legacyURL = [player renderExportForURL:source settings:settings error:&error];
    XCTAssertNotNil(legacyURL, @"%@", error);
    NSDictionary *legacy = [self measureExport:legacyURL];
    XCTAssertGreaterThan([legacy[@"peak"] doubleValue], 0.05);
    XCTAssertLessThan([legacy[@"tail"] doubleValue], [cathedral[@"tail"] doubleValue]);
}

- (void)testLegacySettingsAndRefinedPlayerLayout {
    NSURL *source = [self fixtureWithChannels:2];
    NSString *key = [@"settings." stringByAppendingString:source.lastPathComponent];
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults setObject:@{@"speed":@0.8, @"pitch":@(-200), @"reverb":@40, @"bass":@3, @"reverbPreset":@9} forKey:key];
    [self addTeardownBlock:^{ [defaults removeObjectForKey:key]; }];
    LibraryVC *library = [[[LibraryVC alloc] init] autorelease];
    TrackSettings *settings = [library settingsFor:source];
    XCTAssertEqualWithAccuracy(settings.speed, 0.8f, 0.0001);
    XCTAssertEqualWithAccuracy(settings.reverb, 40, 0.0001);
    XCTAssertEqualWithAccuracy(settings.advanced.lowCut, 180, 0.0001);
    settings.advanced = {YES, YES, 240, 5500, .6f};
    [library saveSettings:settings forURL:source];
    XCTAssertEqualWithAccuracy([library settingsFor:source].advanced.lowCut, 240, 0.0001);

    PlayerVC *player = [[[PlayerVC alloc] init] autorelease];
    player.library = library;
    player.trackURL = source;
    player.audio = [[[AudioController alloc] init] autorelease];
    UINavigationController *navigation = [[[UINavigationController alloc] initWithRootViewController:player] autorelease];
    navigation.view.frame = CGRectMake(0, 0, 430, 932);
    [navigation.view layoutIfNeeded];
    [player.view layoutIfNeeded];
    CGRect cover = [player.coverView convertRect:player.coverView.bounds toView:player.view];
    CGRect title = [player.titleLabel convertRect:player.titleLabel.bounds toView:player.view];
    CGRect transport = [player.playButton convertRect:player.playButton.bounds toView:player.view];
    UISlider *classic = player.sliders[@4];
    CGRect bass = [classic convertRect:classic.bounds toView:player.view];
    CGRect advanced = [player.advancedPreset convertRect:player.advancedPreset.bounds toView:player.view];
    XCTAssertGreaterThan(cover.size.width, 250);
    XCTAssertGreaterThanOrEqual(CGRectGetMinY(title), CGRectGetMaxY(cover));
    XCTAssertGreaterThanOrEqual(CGRectGetMinY(transport), CGRectGetMaxY(title));
    XCTAssertLessThanOrEqual(CGRectGetMaxY(transport), CGRectGetMaxY(player.view.bounds));
    XCTAssertGreaterThan(CGRectGetMinY(advanced), CGRectGetMaxY(bass));
    [player.progressTimer invalidate];
}
@end
