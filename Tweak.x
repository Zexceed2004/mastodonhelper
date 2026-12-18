#import <UIKit/UIKit.h>
#import <AVKit/AVKit.h>
#import <AVFoundation/AVFoundation.h>
#import <Photos/Photos.h>
#import <objc/runtime.h>
#import <mach-o/dyld.h>

#define MASTO_DL_BUTTON_TAG 90210
#define MASTO_TOAST_TAG     90211

#pragma mark - Toast helper (no UIAlertController, so toasts can never collide)

static void MastoToast(UIView *host, NSString *message) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *container = host.window ?: host;
        if (!container) return;

        [[container viewWithTag:MASTO_TOAST_TAG] removeFromSuperview];

        UILabel *label = [[UILabel alloc] init];
        label.tag = MASTO_TOAST_TAG;
        label.text = [NSString stringWithFormat:@"  %@  ", message];
        label.textColor = [UIColor whiteColor];
        label.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.8];
        label.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
        label.textAlignment = NSTextAlignmentCenter;
        label.layer.cornerRadius = 14;
        label.clipsToBounds = YES;
        label.translatesAutoresizingMaskIntoConstraints = NO;
        label.alpha = 0;
        [container addSubview:label];

        [NSLayoutConstraint activateConstraints:@[
            [label.centerXAnchor constraintEqualToAnchor:container.centerXAnchor],
            [label.bottomAnchor constraintEqualToAnchor:container.safeAreaLayoutGuide.bottomAnchor constant:-110],
            [label.heightAnchor constraintEqualToConstant:34],
            [label.widthAnchor constraintLessThanOrEqualToAnchor:container.widthAnchor constant:-40]
        ]];

        [UIView animateWithDuration:0.2 animations:^{ label.alpha = 1; } completion:^(BOOL f) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [UIView animateWithDuration:0.25 animations:^{ label.alpha = 0; } completion:^(BOOL f2) {
                    [label removeFromSuperview];
                }];
            });
        }];
    });
}

#pragma mark - 1. Sensitive media: make the app think every post is already revealed
//
// The official app (org.joinmastodon.app) draws the blur in ContentWarningOverlayView and
// shows only a blurhash placeholder while `Status.isSensitiveToggled` is NO.
// Forcing that Core Data property to YES makes the app reveal the real media by itself.
// The model lives in a dynamic framework that loads after this tweak, so we retry until
// the class exists.

static BOOL gStatusPatched = NO;

static void MastoPatchStatusClass(void) {
    if (gStatusPatched) return;

    Class cls = NSClassFromString(@"CoreDataStack.Status");
    if (!cls) cls = objc_getClass("_TtC13CoreDataStack6Status");
    if (!cls) return;

    IMP imp = imp_implementationWithBlock(^BOOL(id _self) { return YES; });
    class_replaceMethod(cls, NSSelectorFromString(@"isSensitiveToggled"), imp, "B@:");

    gStatusPatched = YES;
    NSLog(@"[MastodonEnhancer] sensitive-media patch installed on %@", cls);
}

static void MastoImageAdded(const struct mach_header *mh, intptr_t slide) {
    MastoPatchStatusClass();
}

#pragma mark - 2. Video download button

@interface AVPlayerViewController (MastodonDownloader)
- (void)masto_downloadVideo:(UIButton *)sender;
@end

%hook AVPlayerViewController

- (void)viewDidAppear:(BOOL)animated {
    %orig;

    if (!self.player) return;

    // In the official app the player is a child of MediaPreviewVideoViewController.
    // Put the button on that parent's view so it sits ABOVE the player and its controls.
    UIView *host = self.view;
    UIViewController *parent = self.parentViewController;
    if (parent && [NSStringFromClass([parent class]) containsString:@"MediaPreviewVideoViewController"]) {
        host = parent.view;
    }
    if (!host) return;

    UIButton *existing = (UIButton *)[host viewWithTag:MASTO_DL_BUTTON_TAG];
    if (existing) {
        [existing removeTarget:nil action:NULL forControlEvents:UIControlEventTouchUpInside];
        [existing addTarget:self action:@selector(masto_downloadVideo:) forControlEvents:UIControlEventTouchUpInside];
        [host bringSubviewToFront:existing];
        return;
    }

    UIButton *dlBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    dlBtn.tag = MASTO_DL_BUTTON_TAG;
    dlBtn.translatesAutoresizingMaskIntoConstraints = NO;
    dlBtn.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.65];
    dlBtn.tintColor = [UIColor whiteColor];
    dlBtn.layer.cornerRadius = 22;
    dlBtn.clipsToBounds = YES;
    dlBtn.accessibilityLabel = @"Download video";

    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:18 weight:UIImageSymbolWeightSemibold];
    [dlBtn setImage:[UIImage systemImageNamed:@"arrow.down.to.line" withConfiguration:config] forState:UIControlStateNormal];
    [dlBtn addTarget:self action:@selector(masto_downloadVideo:) forControlEvents:UIControlEventTouchUpInside];

    [host addSubview:dlBtn];
    [host bringSubviewToFront:dlBtn];

    // Top-right, just under the app's own close / ALT toolbar.
    [NSLayoutConstraint activateConstraints:@[
        [dlBtn.widthAnchor constraintEqualToConstant:44],
        [dlBtn.heightAnchor constraintEqualToConstant:44],
        [dlBtn.trailingAnchor constraintEqualToAnchor:host.safeAreaLayoutGuide.trailingAnchor constant:-16],
        [dlBtn.topAnchor constraintEqualToAnchor:host.safeAreaLayoutGuide.topAnchor constant:68]
    ]];
}

%new
- (void)masto_downloadVideo:(UIButton *)sender {
    UIView *host = sender.superview ?: self.view;

    AVAsset *asset = self.player.currentItem.asset;
    if (![asset isKindOfClass:[AVURLAsset class]]) {
        MastoToast(host, @"Unsupported video stream");
        return;
    }

    NSURL *videoURL = ((AVURLAsset *)asset).URL;
    NSString *scheme = videoURL.scheme.lowercaseString;
    if (!videoURL || !([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]) ||
        [videoURL.pathExtension.lowercaseString isEqualToString:@"m3u8"]) {
        MastoToast(host, @"Unsupported video stream");
        return;
    }

    sender.enabled = NO;
    MastoToast(host, @"Downloading…");

    __weak UIButton *weakBtn = sender;
    void (^reenable)(void) = ^{
        dispatch_async(dispatch_get_main_queue(), ^{ weakBtn.enabled = YES; });
    };

    NSString *ext = videoURL.pathExtension.length ? videoURL.pathExtension : @"mp4";

    NSURLSessionDownloadTask *task = [[NSURLSession sharedSession] downloadTaskWithURL:videoURL
                                                                     completionHandler:^(NSURL *location, NSURLResponse *response, NSError *error) {
        if (error || !location) {
            reenable();
            MastoToast(host, @"Download failed");
            return;
        }

        NSString *tempPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                              [NSString stringWithFormat:@"masto_%@.%@", [[NSUUID UUID] UUIDString], ext]];
        NSURL *tempURL = [NSURL fileURLWithPath:tempPath];
        NSError *moveError = nil;
        if (![[NSFileManager defaultManager] moveItemAtURL:location toURL:tempURL error:&moveError]) {
            reenable();
            MastoToast(host, @"Download failed");
            return;
        }

        [PHPhotoLibrary requestAuthorizationForAccessLevel:PHAccessLevelAddOnly handler:^(PHAuthorizationStatus status) {
            if (status == PHAuthorizationStatusAuthorized || status == PHAuthorizationStatusLimited) {
                [[PHPhotoLibrary sharedPhotoLibrary] performChanges:^{
                    [PHAssetChangeRequest creationRequestForAssetFromVideoAtFileURL:tempURL];
                } completionHandler:^(BOOL success, NSError *saveError) {
                    [[NSFileManager defaultManager] removeItemAtURL:tempURL error:nil];
                    reenable();
                    MastoToast(host, success ? @"Saved to Photos ✓" : @"Failed to save to Photos");
                }];
            } else {
                [[NSFileManager defaultManager] removeItemAtURL:tempURL error:nil];
                reenable();
                MastoToast(host, @"Photos permission denied");
            }
        }];
    }];
    [task resume];
}

%end

#pragma mark - Constructor

%ctor {
    NSLog(@"[MastodonEnhancer] loaded");
    %init;

    MastoPatchStatusClass();
    _dyld_register_func_for_add_image(MastoImageAdded);

    // Retry as the app finishes launching, in case the model framework loads late.
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    for (NSNotificationName name in @[UIApplicationDidFinishLaunchingNotification,
                                      UIApplicationDidBecomeActiveNotification]) {
        [nc addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *n) {
            MastoPatchStatusClass();
        }];
    }
    for (NSNumber *delay in @[@1, @3, @6]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ MastoPatchStatusClass(); });
    }
}
