 //
//  AppDelegate.h
//  BeardedSpice
//
//  Created by Tyler Rhodes on 12/8/13.
//  Copyright (c) 2013 Tyler Rhodes / Jose Falcon. All rights reserved.
//

#import <Cocoa/Cocoa.h>

#import "TabAdapter.h"
#import "BeardedSpiceHostAppProtocol.h"

#define APPDELEGATE     (AppDelegate *)([[NSApplication sharedApplication] delegate])

@class runningSBApplication;
@class BSActiveTab;

/////////////////////////////////////////////////////////////////////////

extern BOOL accessibilityApiEnabled;

@interface AppDelegate : NSObject <NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation, BeardedSpiceHostAppProtocol> {
    IBOutlet NSMenu *statusMenu;
}

@property (nonatomic, readonly) dispatch_queue_t workingQueue;
@property (nonatomic, strong) BSActiveTab *activeApp;
@property (nonatomic, readonly) NSWindowController *preferencesWindowController;

- (IBAction)checkForUpdates:(id)sender;
- (IBAction)openPreferences:(id)sender;
- (IBAction)clickAboutFromStatusMenu:(id)sender;

@end
