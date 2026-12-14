//
//  ControllerRowView.swift
//  Beardie
//
//  Copyright © 2026 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import SwiftUI

/// One controller row: Manage checkbox, icon, name/subtitle and the forget
/// button for native and web controllers. Sonos rows never show a trash button.
struct ControllerRowView: View {

    let row: ControllersStore.Row
    @ObservedObject var store: ControllersStore

    var body: some View {
        HStack(spacing: 10) {
            Toggle(
                "",
                isOn: Binding(
                    get: { row.enabled },
                    set: { store.setEnabled($0, for: row) }
                )
            )
            .toggleStyle(.checkbox)
            .labelsHidden()
            .accessibilityLabel(row.displayName)
            .accessibilityIdentifier("controllers.enabled.\(row.id)")

            ControllerIconView(row: row)

            VStack(alignment: .leading, spacing: 1) {
                Text(row.displayName)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let detail = row.detail {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Spacer(minLength: 8)

            if let record = row.record {
                Button {
                    store.requestForget(record)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 12))
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Forget \(record.displayName)")
                .accessibilityIdentifier("controllers.delete.\(row.id)")
                .help("Forget \(record.displayName)")
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 2)
        .opacity(row.enabled ? 1 : 0.55)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("controllers.row.\(row.id)")
    }
}
