import DuckoCore
import SwiftUI

struct RoomSubjectView: View {
    @Bindable var windowState: ChatWindowState
    @FocusState private var isTopicFieldFocused: Bool

    private var subject: String? {
        windowState.roomSubject
    }

    var body: some View {
        HStack {
            if windowState.isEditingTopic {
                TextField("Room topic", text: $windowState.topicDraft)
                    .textFieldStyle(.roundedBorder)
                    .focused($isTopicFieldFocused)
                    .onAppear { isTopicFieldFocused = true }
                    .accessibilityIdentifier("room-topic-field")

                Button("Save") {
                    Task { await windowState.saveTopic() }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(windowState.isSavingTopic || !windowState.canChangeTopic)
                .accessibilityIdentifier("room-topic-save-button")

                Button("Cancel") {
                    windowState.cancelEditingTopic()
                }
                .controlSize(.small)
                .accessibilityIdentifier("room-topic-cancel-button")
            } else {
                Text(joiningLines: subject ?? "No topic set")
                    .font(.callout)
                    .foregroundStyle(subject != nil ? .primary : .tertiary)
                    .singleLine()
                    .accessibilityIdentifier("room-topic-text")

                Spacer()

                if windowState.canChangeTopic {
                    Button {
                        windowState.startEditingTopic()
                    } label: {
                        Image(systemName: "pencil")
                            .font(.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .tooltip("Edit Topic")
                    .accessibilityLabel("Edit Topic")
                    .accessibilityIdentifier("room-topic-edit-button")
                }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 4)
        .containerAccessibilityIdentifier("room-subject-view")
    }
}
