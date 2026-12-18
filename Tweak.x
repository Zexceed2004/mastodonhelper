#import <UIKit/UIKit.h>
#import <AVKit/AVKit.h>
#import <AVFoundation/AVFoundation.h>
#import <Photos/Photos.h>
#import <objc/runtime.h>

static void ShowToast(UIViewController *vc, NSString *message) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:nil
                                                                       message:message
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [vc presentViewController:alert animated:YES completion:nil];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [alert dismissViewControllerAnimated:YES completion:nil];
        });
    });
}

#pragma mark - 1. In-App Video Downloader (AVPlayerViewController)

@interface AVPlayerViewController (MastodonDownloader)
- (void)masto_downloadVideo:(UIButton *)sender;
@end

%hook AVPlayerViewController

- (void)viewDidAppear:(BOOL)animated {
    %orig;

    if ([self.view viewWithTag:90210]) return;

    UIButton *dlBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    dlBtn.tag = 90210;
    dlBtn.translatesAutoresizingMaskIntoConstraints = NO;
    dlBtn.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.65];
    dlBtn.tintColor = [UIColor whiteColor];
    dlBtn.layer.cornerRadius = 18;
    dlBtn.clipsToBounds = YES;

    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIImageSymbolWeightSemibold];
    [dlBtn setImage:[UIImage systemImageNamed:@"arrow.down.to.line" withConfiguration:config] forState:UIControlStateNormal];
    [dlBtn addTarget:self action:@selector(masto_downloadVideo:) forControlEvents:UIControlEventTouchUpInside];

    [self.view addSubview:dlBtn];

    [NSLayoutConstraint activateConstraints:@[
        [dlBtn.widthAnchor constraintEqualToConstant:36],
        [dlBtn.heightAnchor constraintEqualToConstant:36],
        [dlBtn.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor constant:-16],
        [dlBtn.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-72]
    ]];
}

%new
- (void)masto_downloadVideo:(UIButton *)sender {
    AVAsset *asset = self.player.currentItem.asset;
    if (![asset isKindOfClass:[AVURLAsset class]]) {
        ShowToast(self, @"Unsupported video stream");
        return;
    }

    NSURL *videoURL = ((AVURLAsset *)asset).URL;
    if (!videoURL) return;

    sender.enabled = NO;
    ShowToast(self, @"Downloading video...");

    NSURLSessionDownloadTask *task = [[NSURLSession sharedSession] downloadTaskWithURL:videoURL
                                                                     completionHandler:^(NSURL *location, NSURLResponse *response, NSError *error) {
        if (error || !location) {
            dispatch_async(dispatch_get_main_queue(), ^{ sender.enabled = YES; });
            ShowToast(self, @"Download failed");
            return;
        }

        NSString *tempPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                              [NSString stringWithFormat:@"masto_%@.mp4", [[NSUUID UUID] UUIDString]]];
        NSURL *tempURL = [NSURL fileURLWithPath:tempPath];
        [[NSFileManager defaultManager] moveItemAtURL:location toURL:tempURL error:nil];

        [PHPhotoLibrary requestAuthorizationForAccessLevel:PHAccessLevelAddOnly handler:^(PHAuthorizationStatus status) {
            if (status == PHAuthorizationStatusAuthorized || status == PHAuthorizationStatusLimited) {
                [[PHPhotoLibrary sharedPhotoLibrary] performChanges:^{
                    [PHAssetChangeRequest creationRequestForAssetFromVideoAtFileURL:tempURL];
                } completionHandler:^(BOOL success, NSError *saveError) {
                    [[NSFileManager defaultManager] removeItemAtURL:tempURL error:nil];
                    dispatch_async(dispatch_get_main_queue(), ^{ sender.enabled = YES; });
                    ShowToast(self, success ? @"Saved to Photos" : @"Failed to save to Photos");
                }];
            } else {
                dispatch_async(dispatch_get_main_queue(), ^{ sender.enabled = YES; });
                ShowToast(self, @"Photos permission denied");
            }
        }];
    }];
    [task resume];
}

%end

#pragma mark - 2. Disable "Tap to View" Sensitive Media Blur

%hook UIVisualEffectView

- (void)didMoveToWindow {
    %orig;
    if (!self.window) return;

    UIView *superview = self.superview;
    while (superview) {
        NSString *className = NSStringFromClass([superview class]);
        if ([className containsString:@"Spoiler"] ||
            [className containsString:@"Sensitive"] ||
            [className containsString:@"MediaView"]) {
            self.hidden = YES;
            self.alpha = 0.0;
            self.userInteractionEnabled = NO;
            if (self.superview && ![NSStringFromClass([self.superview class]) containsString:@"MediaView"]) {
                self.superview.hidden = YES;
                self.superview.userInteractionEnabled = NO;
            }
            break;
        }
        superview = superview.superview;
    }
}

%end
