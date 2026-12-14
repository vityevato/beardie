//
//  ControllerIconView.swift
//  Beardie
//
//  Copyright © 2026 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import AppKit
import SwiftUI

/// Small, non-blocking row icon. Native applications use the running app icon
/// when it is available and a letter otherwise; web players and Sonos rooms use
/// system glyphs. Artwork and favicons are intentionally not fetched per row.
struct ControllerIconView: View {

    let row: ControllersStore.Row

    var body: some View {
        Group {
            switch row.kind {
            case .apps:
                if let icon = row.applicationIcon {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                } else {
                    LetterIcon(letter: row.initial)
                }
            case .web:
                Image(systemName: "globe")
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(.secondary)
            case .sonos:
                Image(systemName: "hifispeaker.fill")
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 28, height: 28)
        .accessibilityHidden(true)
    }
}

private struct LetterIcon: View {

    let letter: String

    var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color.secondary.opacity(0.16))
            .overlay {
                Text(letter)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
    }
}
