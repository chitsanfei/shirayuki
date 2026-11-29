import SwiftUI

/// iMessage-style capsule text input paired with a circular send or stop button.
struct AgentChatComposerBar: View {
    @Binding var text: String
    let isLoading: Bool
    let onSend: () -> Void
    let onStop: () -> Void

    @ObservedObject private var localization = AppLocalization.shared
    @Environment(\.colorScheme) private var colorScheme

    private var canSend: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField(
                localization.text("agent.input.placeholder"),
                text: $text,
                axis: .vertical
            )
            .font(.body)
            .lineLimit(1...5)
            .submitLabel(.send)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .frame(minHeight: 40)
            .background(
                fieldSurfaceFill,
                in: RoundedRectangle(cornerRadius: 20, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(AgentChatPalette.composerFieldStroke(for: colorScheme), lineWidth: 0.8)
            }
            .accessibilityIdentifier("agentInput")
            .onSubmit(onSend)

            if isLoading {
                Button(action: onStop) {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.primary)
                        .frame(width: 36, height: 36)
                        .background(Color.secondary.opacity(0.16), in: Circle())
                        .frame(minWidth: 40, minHeight: 40)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("agentStopButton")
                .accessibilityLabel(localization.text("agent.stop"))
            } else {
                Button(action: onSend) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(
                            AgentChatPalette.sendButtonFill(
                                isEnabled: canSend,
                                colorScheme: colorScheme
                            ),
                            in: Circle()
                        )
                        .frame(minWidth: 40, minHeight: 40)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .accessibilityIdentifier("agentSendButton")
                .accessibilityLabel(localization.text("agent.send"))
            }
        }
    }

    private var fieldSurfaceFill: Color {
        colorScheme == .dark
            ? AgentChatPalette.composerFieldFill(for: colorScheme)
            : Color.black.opacity(0.045)
    }
}
