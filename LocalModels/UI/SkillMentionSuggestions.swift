import SwiftUI

struct SkillMentionSuggestions: View {
    let matches: [ChatSkill]
    let libraryIsEmpty: Bool
    let onSelect: (ChatSkill) -> Void
    let onManage: () -> Void
    let onDismiss: () -> Void

    @State private var measuredRowsHeight: CGFloat?
    @State private var measuredMatches: [ChatSkill] = []

    private var listHeight: CGFloat {
        // 66pt rows plus their dividers are the initial ideal height. Measure
        // the actual wrapped labels, then cap the viewport for a long library.
        let measured = measuredMatches == matches ? measuredRowsHeight : nil
        return min(272, measured ?? CGFloat(matches.count) * 67)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Скиллы")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(KonturTheme.muted)
                Spacer(minLength: 0)
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(KonturTheme.muted)
                        .frame(width: 40, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Закрыть предложения скиллов")
                .accessibilityIdentifier("dismissSkillSuggestions")
            }
            .padding(.leading, 12)
            .padding(.trailing, 4)

            if matches.isEmpty {
                emptyState
            } else {
                ScrollView {
                    rows.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        measuredMatches = matches
                        measuredRowsHeight = height
                    }
                }
                .id(matches.map(\.id))
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.never)
                .frame(idealHeight: listHeight, maxHeight: listHeight)
            }
        }
        .modifier(KonturPanel(cornerRadius: 18))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("skillSuggestions")
        .accessibilityAction(.escape, onDismiss)
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(matches) { skill in
                if skill.id != matches.first?.id {
                    Divider().overlay(KonturTheme.line)
                        .padding(.horizontal, 12)
                }
                Button { onSelect(skill) } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "doc.text")
                            .font(.body)
                            .foregroundStyle(KonturTheme.accent)
                            .frame(width: 32, height: 32)
                            .background(KonturTheme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            ViewThatFits(in: .horizontal) {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    title(skill).fixedSize()
                                    Spacer(minLength: 0)
                                    command(skill).fixedSize()
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    title(skill)
                                    command(skill)
                                }
                            }
                            if !skill.description.isEmpty {
                                Text(skill.description)
                                    .font(.caption)
                                    .foregroundStyle(KonturTheme.muted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(minHeight: 66)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("skillSuggestion-\(skill.name)")
            }
        }
    }

    private func title(_ skill: ChatSkill) -> some View {
        Text(skill.title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(KonturTheme.text)
            .multilineTextAlignment(.leading)
    }

    private func command(_ skill: ChatSkill) -> some View {
        Text(skill.mention)
            .font(.caption.monospaced())
            .foregroundStyle(KonturTheme.muted)
            .multilineTextAlignment(.leading)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(libraryIsEmpty ? "Скиллов пока нет" : "Совпадений нет")
                .font(.subheadline.weight(.semibold))
                .accessibilityIdentifier(libraryIsEmpty ? "skillSuggestionsEmpty" : "skillSuggestionsNoMatches")
            Text(libraryIsEmpty ? "Добавьте или импортируйте скилл." : "Измените запрос или выберите другой скилл.")
                .font(.caption)
                .foregroundStyle(KonturTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
            Divider().overlay(KonturTheme.line)
            Button(action: onManage) {
                HStack {
                    Label("Управление скиллами", systemImage: "doc.text")
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(KonturTheme.accent)
                .frame(minHeight: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("manageSkillsFromComposer")
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }
}
