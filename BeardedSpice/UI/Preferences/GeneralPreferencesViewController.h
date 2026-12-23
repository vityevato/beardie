//
//  GeneralPreferencesViewController.h
//  BeardedSpice
//
//  Created by Jose Falcon on 12/18/13.
//  Copyright (c) 2013 Tyler Rhodes / Jose Falcon. All rights reserved.
//

#import <Cocoa/Cocoa.h>
#import "MASPreferencesViewController.h"

/////////////////////////////////////////////////////////////////////////
#pragma mark Notifications

extern NSString *const GeneralPreferencesAutoPauseChangedNoticiation;

/////////////////////////////////////////////////////////////////////////
#pragma mark Defaults Keys

extern NSString *const BeardedSpiceAlwaysShowNotification;
extern NSString *const BeardedSpiceRemoveHeadphonesAutopause;
extern NSString *const BeardedSpiceLaunchAtLogin;
extern NSString *const BeardedSpiceShowProgress;
extern NSString *const BeardedSpiceCustomVolumeControl;

/////////////////////////////////////////////////////////////////////////
#pragma mark - GeneralPreferencesViewController
/////////////////////////////////////////////////////////////////////////

@interface GeneralPreferencesViewController : NSViewController <MASPreferencesViewController>

@property (weak) IBOutlet NSButton *firstResponderView;
@property (weak) IBOutlet NSButton *getExtensionsButton;

/////////////////////////////////////////////////////////////////////////
#pragma mark Actions

- (IBAction)toggleLaunchAtStartup:(id)sender;
- (IBAction)toggleAutoPause:(id)sender;
- (IBAction)toggleHideMenuBar:(id)sender;
- (IBAction)clickGetExtensions:(id)sender;

@end
