//
//  GeneralPreferencesViewController.m
//  BeardedSpice
//
//  Created by Jose Falcon on 12/18/13.
//  Copyright (c) 2013 Tyler Rhodes / Jose Falcon. All rights reserved.
//

#import "GeneralPreferencesViewController.h"
#import "BSLaunchAtLogin.h"
#import "Beardie-Swift.h"


NSString *const GeneralPreferencesAutoPauseChangedNoticiation = @"GeneralPreferencesAutoPauseChangedNoticiation";

NSString *const BeardedSpiceAlwaysShowNotification = @"BeardedSpiceAlwaysShowNotification";
NSString *const BeardedSpiceRemoveHeadphonesAutopause = @"BeardedSpiceRemoveHeadphonesAutopause";
NSString *const BeardedSpiceLaunchAtLogin = @"BeardedSpiceLaunchAtLogin";
NSString *const BeardedSpiceShowProgress = @"BeardedSpiceShowProgress";
NSString *const BeardedSpiceCustomVolumeControl = @"BeardedSpiceCustomVolumeControl";

@implementation GeneralPreferencesViewController

- (id)init{

    self = [super initWithNibName:@"GeneralPreferencesView" bundle:nil];
    if (self) {

    }
    return self;
}

- (NSString *)viewIdentifier
{
    return [GeneralPreferencesViewController className];
}

- (NSImage *)toolbarItemImage
{
    return [NSImage imageNamed:NSImageNamePreferencesGeneral];
}

- (NSString *)toolbarItemLabel
{
    return BSLocalizedString(@"General", @"Toolbar item name for the General preference pane");
}

- (void)viewDidLoad {
    [super viewDidLoad];

    self.getExtensionsButton.accessibilityIdentifier = @"general.getExtensions";
}

- (void)viewWillAppear{

    [self repairLaunchAtLogin];
}


- (NSView *)initialKeyView{

    return self.firstResponderView;
}

/////////////////////////////////////////////////////////////////////////
#pragma mark Actions
/////////////////////////////////////////////////////////////////////////

- (IBAction)toggleLaunchAtStartup:(id)sender{

    BOOL shouldBeLaunchAtLogin = [[NSUserDefaults standardUserDefaults] boolForKey:BeardedSpiceLaunchAtLogin];
    // We launch Controller of the "Launch at Login" in concurrent queue,
    //because probability exists of hanging app on obtaining list of the login items.
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        BSLaunchAtLogin *loginItem = [[BSLaunchAtLogin alloc] initWithIdentifier:BS_LAUNCHER_BUNDLE_ID];
        loginItem.startAtLogin = shouldBeLaunchAtLogin;
    });
}

- (IBAction)toggleAutoPause:(id)sender {

    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter]
         postNotificationName:GeneralPreferencesAutoPauseChangedNoticiation
         object:self];
    });

}

- (IBAction)toggleHideMenuBar:(id)sender {
    [UIController.statusBarMenu updateVisibility];
}

- (IBAction)clickGetExtensions:(id)sender {
    [[BSBrowserExtensionsController singleton] openGetExtensions];
}

/////////////////////////////////////////////////////////////////////////
#pragma mark Private Methods

// Repairs user defaults from login items.
- (void)repairLaunchAtLogin{

    // We launch Controller of the "Launch at Login" in concurrent queue,
    //because probability exists of hanging app on obtaining list of the login items.
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        BSLaunchAtLogin *loginItem = [[BSLaunchAtLogin alloc] initWithIdentifier:BS_LAUNCHER_BUNDLE_ID];
        BOOL val = loginItem.startAtLogin;
        dispatch_async(dispatch_get_main_queue(), ^{
            [[NSUserDefaults standardUserDefaults] setBool:val forKey:BeardedSpiceLaunchAtLogin];

        });
    });
}

@end
