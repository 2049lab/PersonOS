// Only the two disposable, uniquely named test bundles use this non-interactive driver.
#import <AppKit/AppKit.h>
#import <Sparkle/Sparkle.h>

static NSString *folder(void) {
    return NSBundle.mainBundle.bundlePath.stringByDeletingLastPathComponent;
}

static void record(NSString *event) {
    NSString *file = [folder() stringByAppendingPathComponent:@"events"];
    NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:file];
    if (!handle) exit(3);
    [handle seekToEndOfFile];
    [handle writeData:[[event stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding]];
    [handle closeFile];
}

static void failure(NSError *err) {
    record([NSString stringWithFormat:@"FAILED %@ %@", err, err.userInfo]);
    exit(2);
}

@interface Rehearsal : NSObject <NSApplicationDelegate, SPUUserDriver, SPUUpdaterDelegate>
@property (nonatomic, strong) SPUUpdater *updater;
@property (nonatomic) BOOL deferred;
@end

@implementation Rehearsal
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    NSBundle *app = NSBundle.mainBundle;
    NSString *version = [app objectForInfoDictionaryKey:@"CFBundleVersion"];
    NSString *path = [folder() stringByAppendingPathComponent:@"owner"];
    NSString *owner = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    NSURL *feed = [NSURL URLWithString:[app objectForInfoDictionaryKey:@"SUFeedURL"]];
    if (![owner hasPrefix:@"org.example.PersonOSRehearsal."] || ![owner isEqual:app.bundleIdentifier] ||
        ![feed.host isEqual:@"127.0.0.1"] || ![feed.path isEqual:@"/preview.xml"]) exit(4);
    record([@"launch " stringByAppendingString:version]);
    if ([version isEqual:@"26"]) exit(0);
    if (![version isEqual:@"25"]) exit(5);
    self.updater = [[SPUUpdater alloc] initWithHostBundle:app applicationBundle:app userDriver:self delegate:self];
    NSError *error = nil;
    if (![self.updater startUpdater:&error]) failure(error);
    [self.updater checkForUpdates];
}
- (NSSet<NSString *> *)allowedChannelsForUpdater:(SPUUpdater *)updater {
    return [NSSet setWithObject:@"preview"];
}
- (void)showUpdateFoundWithAppcastItem:(SUAppcastItem *)item state:(SPUUserUpdateState *)state
                                 reply:(void (^)(SPUUserUpdateChoice))reply {
    NSURL *feed = [NSURL URLWithString:[NSBundle.mainBundle objectForInfoDictionaryKey:@"SUFeedURL"]];
    NSURL *image = [NSURL URLWithString:@"/update.dmg" relativeToURL:feed].absoluteURL;
    if (![item.versionString isEqual:@"26"] || ![item.displayVersionString isEqual:@"0.2.0"] ||
        ![item.channel isEqual:@"preview"] || ![item.fileURL isEqual:image] || item.contentLength <= 0 ||
        item.signingValidationStatus != SPUAppcastSigningValidationStatusSucceeded ||
        ![item.installationType isEqual:@"application"] || item.isInformationOnlyUpdate) exit(6);
    if (!self.deferred) {
        self.deferred = YES;
        record(@"defer");
        reply(SPUUserUpdateChoiceDismiss);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            [self.updater checkForUpdates];
        });
    } else {
        record(@"accept");
        reply(SPUUserUpdateChoiceInstall);
    }
}
- (void)showReadyToInstallAndRelaunch:(void (^)(SPUUserUpdateChoice))reply {
    record(@"install");
    reply(SPUUserUpdateChoiceInstall);
}
- (void)showUpdaterError:(NSError *)error acknowledgement:(void (^)(void))ack { failure(error); }
- (void)showUpdateNotFoundWithError:(NSError *)error acknowledgement:(void (^)(void))ack { failure(error); }
- (void)showUpdatePermissionRequest:(SPUUpdatePermissionRequest *)req reply:(void (^)(SUUpdatePermissionResponse *))reply { exit(7); }
- (void)showUserInitiatedUpdateCheckWithCancellation:(void (^)(void))cancel { record(@"check"); }
- (void)showUpdateReleaseNotesWithDownloadData:(SPUDownloadData *)data {}
- (void)showUpdateReleaseNotesFailedToDownloadWithError:(NSError *)error { failure(error); }
- (void)showDownloadInitiatedWithCancellation:(void (^)(void))cancel { record(@"download"); }
- (void)showDownloadDidReceiveExpectedContentLength:(uint64_t)bytes {}
- (void)showDownloadDidReceiveDataOfLength:(uint64_t)length {}
- (void)showDownloadDidStartExtractingUpdate { record(@"extract"); }
- (void)showExtractionReceivedProgress:(double)progress {}
- (void)showInstallingUpdateWithApplicationTerminated:(BOOL)terminated retryTerminatingApplication:(void (^)(void))retry {}
- (void)showUpdateInstalledAndRelaunched:(BOOL)relaunched acknowledgement:(void (^)(void))ack { ack(); }
- (void)dismissUpdateInstallation {}
@end

int main(void) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyProhibited];
        __attribute__((objc_precise_lifetime)) Rehearsal *delegate = [Rehearsal new];
        app.delegate = delegate;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 180 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ exit(8); });
        [app run];
    }
    return 0;
}
