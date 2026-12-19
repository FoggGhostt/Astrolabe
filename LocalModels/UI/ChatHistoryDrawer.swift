import SwiftUI

struct ChatHistoryDrawer: View {
    let sessions: [ChatSession]
    let currentID: UUID
    let onClose: () -> Void
    let onNew: () -> Void
    let onOpen: (UUID) -> Void
    let onDelete: (UUID) -> Void
    let onModels: () -> Void
    let onSkills: () -> Void
    let onTools: () -> Void
    let onSettings: () -> Void

    @State private var pendingDeletion: ChatSession?
    @AccessibilityFocusState private var headingFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 16)
                .padding(.top, 9)
                .padding(.bottom, 15)

            newChatButton
                .padding(.horizontal, 16)
                .padding(.bottom, 14)

            Rectangle()
                .fill(KonturTheme.line)
                .frame(height: 1)
                .accessibilityHidden(true)

            ScrollView {
                if sessions.isEmpty {
                    emptyHistory
                } else {
                    LazyVStack(spacing: 5) {
                        ForEach(sessions) { session in
                            sessionRow(session)
                        }
                    }
                    .padding(12)
                }
            }
            .scrollBounceBehavior(.basedOnSize)

            drawerActions
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            KonturTheme.surface.ignoresSafeArea(.container, edges: [.leading, .top, .bottom])
        }
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(KonturTheme.line)
                .frame(width: 1)
                .ignoresSafeArea(.container, edges: .vertical)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .shadow(color: .black.opacity(0.35), radius: 24, x: 12)
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape, onClose)
        .accessibilityIdentifier("chatHistoryDrawer")
        .onAppear { headingFocused = true }
        .confirmationDialog(
            "Удалить чат?",
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { if !$0 { pendingDeletion = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { session in
            Button("Удалить чат", role: .destructive) { onDelete(session.id) }
        } message: { session in
            Text(session.title)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text("Чаты")
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($headingFocused)
            Spacer(minLength: 0)
            KonturIconButton(title: "Закрыть список чатов", icon: "xmark", action: onClose)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("closeChatHistory")
        }
    }

    private var newChatButton: some View {
        Button(action: onNew) {
            Label("Новый чат", systemImage: "square.and.pencil")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(KonturTheme.accentInk)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                .background(KonturTheme.accent, in: RoundedRectangle(cornerRadius: 14))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("newChatFromHistory")
    }

    private var emptyHistory: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.title3.weight(.medium))
                .foregroundStyle(KonturTheme.accent)
                .accessibilityHidden(true)
            Text("История пока пуста")
                .font(.subheadline.weight(.semibold))
            Text("Здесь будут ваши чаты.")
                .font(.subheadline)
                .foregroundStyle(KonturTheme.muted)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(KonturTheme.raised, in: RoundedRectangle(cornerRadius: 14))
        .padding(16)
    }

    private var drawerActions: some View {
        VStack(spacing: 8) {
            footerButton("Управление моделями", icon: "square.stack", id: "openModelManager", action: onModels)
            footerButton("Скиллы", icon: "doc.text", id: "openSkills", action: onSkills)
            footerButton("Инструменты", icon: "wrench.and.screwdriver", id: "openChatTools", action: onTools)
            footerButton("Настройки", icon: "gearshape", id: "openAppSettings", action: onSettings)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(alignment: .top) {
            Rectangle()
                .fill(KonturTheme.line)
                .frame(height: 1)
                .accessibilityHidden(true)
        }
    }

    private func footerButton(_ title: String, icon: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Label(title, systemImage: icon)
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(KonturTheme.muted)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(minHeight: 46)
            .modifier(KonturPanel(cornerRadius: 13))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private func sessionRow(_ session: ChatSession) -> some View {
        let isCurrent = currentID == session.id
        return HStack(spacing: 0) {
            Button {
                onOpen(session.id)
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: isCurrent ? "bubble.left.fill" : "bubble.left")
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 20)
                        .padding(.top, 2)
                        .foregroundStyle(isCurrent ? KonturTheme.accent : KonturTheme.muted)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(session.title)
                            .font(.subheadline.weight(isCurrent ? .semibold : .medium))
                            .foregroundStyle(KonturTheme.text)
                            .lineLimit(2)
                        Text(session.updatedAt, format: .dateTime.day().month(.abbreviated).hour().minute())
                            .font(.caption2)
                            .foregroundStyle(KonturTheme.muted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 10)
                .padding(.vertical, 10)
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isCurrent ? .isSelected : [])
            .accessibilityIdentifier("historyChat-\(session.id.uuidString)")

            Menu {
                Button("Удалить чат", systemImage: "trash", role: .destructive) {
                    pendingDeletion = session
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(KonturTheme.muted)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .accessibilityLabel("Действия для чата \(session.title)")
        }
        .background {
            if isCurrent {
                RoundedRectangle(cornerRadius: 12)
                    .fill(KonturTheme.accent.opacity(0.12))
            }
        }
    }
}
