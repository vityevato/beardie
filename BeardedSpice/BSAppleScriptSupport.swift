//
//  BSAppleScriptSupport.swift
//  Beardie
//
//  Created by Quentin Carnicelli on 9/7/16.
//  Copyright (c) 2015 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import AppKit
import Foundation

@objc(BSAppleScriptPlayPauseCommand)
final class AppleScriptPlayPauseCommand: NSScriptCommand {

    override func performDefaultImplementation() -> Any? {
        (NSApp.delegate as? AppDelegate)?.playPauseToggle()
        return nil
    }
}

@objc(BSAppleScriptNextCommand)
final class AppleScriptNextCommand: NSScriptCommand {

    override func performDefaultImplementation() -> Any? {
        (NSApp.delegate as? AppDelegate)?.nextTrack()
        return nil
    }
}

@objc(BSAppleScriptPrevCommand)
final class AppleScriptPreviousCommand: NSScriptCommand {

    override func performDefaultImplementation() -> Any? {
        (NSApp.delegate as? AppDelegate)?.previousTrack()
        return nil
    }
}
