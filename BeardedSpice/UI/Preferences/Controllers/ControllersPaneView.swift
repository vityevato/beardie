//
//  ControllersPaneView.swift
//  Beardie
//
//  Copyright © 2026 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import SwiftUI

/// SwiftUI content of the Controllers preferences pane. The persistent
/// native/web list comes from `ControllerRegistry`; Sonos rooms are read live
/// from `SonosRoomsController`.
struct ControllersPaneView: View {

    @ObservedObject var store: ControllersStore
    let searchReference: ControllersSearchFieldReference

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Controllers")
                .font(.title2)
                .fontWeight(.semibold)

            Text(
                "Players found automatically. Uncheck a checkbox to exclude a player; "
                    + "use the trash to forget it."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            ControllersSearchField(text: $store.filterText, reference: searchReference)

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(store.sections) { section in
                        ControllerGroupHeaderView(section: section)
                        ForEach(section.rows) { row in
                            ControllerRowView(row: row, store: store)
                        }
                    }

                    if store.sections.isEmpty {
                        Text(emptyMessage)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 12)
                            .accessibilityIdentifier("controllers.empty")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityIdentifier("controllers.table")
        }
        .padding(24)
        .frame(minWidth: 540, minHeight: 480, alignment: .topLeading)
        .alert(item: $store.pendingForget) { record in
            Alert(
                title: Text("Forget \"\(record.displayName)\"?"),
                message: Text(
                    "Beardie will remove this controller from the list. It will come back "
                        + "if Beardie discovers it again. To keep it excluded, uncheck its "
                        + "checkbox instead."
                ),
                primaryButton: .destructive(Text("Forget")) {
                    store.confirmForget()
                },
                secondaryButton: .cancel(Text("Cancel")) {
                    store.cancelForget()
                }
            )
        }
    }

    private var emptyMessage: String {
        if store.isFiltering {
            return "No controllers match \"\(store.filterText)\"."
        }
        return "No controllers found. Start playback in an app or a browser tab."
    }
}

private struct ControllerGroupHeaderView: View {

    let section: ControllersStore.Section

    var body: some View {
        HStack(spacing: 6) {
            Text(section.title)
                .font(.caption)
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)
            Text("\(section.rows.count)")
                .font(.caption)
                .foregroundStyle(.tertiary)
            Spacer(minLength: 0)
        }
        .padding(.top, section.id == ControllersStore.GroupID.apps.rawValue ? 0 : 12)
        .padding(.bottom, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(section.title), \(section.rows.count)")
        .accessibilityIdentifier("controllers.group.\(section.id)")
    }
}
