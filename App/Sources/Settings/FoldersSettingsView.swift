import ShelfCore
import SwiftUI

/// Watched folders (ADR 0020): each with its state, an on/off switch, and the rules for what it takes. Then the folders
/// actions copy and move items to (ADR 0021).
struct FoldersSettingsView: View {
    @ObservedObject var folders: WatchedFolders
    @ObservedObject var savedFolders: SavedFolders

    var body: some View {
        Form {
            Section {
                if !folders.isAvailable {
                    Text("Holdall couldn't read its list of watched folders, so it isn't watching any.")
                        .foregroundStyle(.secondary)
                } else if folders.rows.isEmpty {
                    Text("No folders yet.").foregroundStyle(.secondary)
                }
                ForEach(folders.rows) { row in
                    FolderRow(row: row, folders: folders, expanded: $folders.expanded)
                }
            } header: {
                Text("Watched Folders")
            } footer: {
                Text(
                    "New files in these folders appear on a shelf of their own, named after the folder. Files already there are left alone, and nothing in the folder is changed."
                )
                .settingsFootnote()
            }
            Section {
                HStack {
                    Button("Add Folder…") { folders.chooseFolder() }
                    Button("Watch Screenshots…") { folders.watchScreenshots() }
                    Spacer()
                }
                .disabled(!folders.isAvailable || folders.rows.count >= WatchedFolderStore.limit)
            } footer: {
                if let problem = folders.problem {
                    Text(problem).settingsFootnote().foregroundStyle(.red)
                }
            }
            Section {
                if !savedFolders.isAvailable {
                    Text("Holdall couldn't read its list of saved folders, so it asks each time.")
                        .foregroundStyle(.secondary)
                } else if savedFolders.rows.isEmpty {
                    Text("No folders yet.").foregroundStyle(.secondary)
                }
                ForEach(savedFolders.rows) { row in
                    HStack(spacing: 8) {
                        Image(systemName: "folder").foregroundStyle(.secondary).frame(width: 18)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(row.name)
                            Text((row.path as NSString).abbreviatingWithTildeInPath)
                                .font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Button {
                            savedFolders.remove(row.id)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Forget “\(row.name)”")
                        .accessibilityLabel("Forget \(row.name)")
                    }
                }
            } header: {
                Text("Saved Folders")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(
                        "Folders you copied or moved items to with Copy to Folder… or Move to Folder… (⌘K on a shelf). They're offered by name after the first time, most recent first."
                    )
                    .settingsFootnote()
                    if let problem = savedFolders.problem {
                        Text(problem).settingsFootnote().foregroundStyle(.red)
                    }
                }
            }
        }
        .settingsPane()
    }
}

private struct FolderRow: View {
    let row: WatchedFolders.Row
    let folders: WatchedFolders
    @Binding var expanded: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: row.rules == .screenshots ? "camera.viewfinder" : "folder")
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.name)
                    Text(status).font(.caption).foregroundStyle(row.state == .missing ? .orange : .secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                if row.state == .missing {
                    Button("Choose Again…") { folders.chooseAgain(row.id) }.controlSize(.small)
                }
                Toggle("Watch \(row.name)", isOn: watching).labelsHidden().toggleStyle(.switch).controlSize(.small)
                Button {
                    folders.remove(row.id)
                } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.borderless)
                .help("Stop watching “\(row.name)”")
                .accessibilityLabel("Stop watching \(row.name)")
            }
            DisclosureGroup(isExpanded: isExpanded) {
                RulesEditor(rules: rules)
            } label: {
                Text(row.rules.summary).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var status: String {
        switch row.state {
        case .starting: "Starting…"
        case .watching: row.path.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "Watching"
        case .paused: "Off"
        case .missing: "Can't find or open the folder"
        }
    }

    private var watching: Binding<Bool> {
        Binding(get: { row.state != .paused }, set: { folders.setPaused(row.id, !$0) })
    }

    private var isExpanded: Binding<Bool> {
        Binding(get: { expanded == row.id }, set: { expanded = $0 ? row.id : nil })
    }

    private var rules: Binding<WatchRules> {
        Binding(get: { row.rules }, set: { folders.setRules(row.id, $0) })
    }
}

private struct RulesEditor: View {
    @Binding var rules: WatchRules

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if rules.criteria.count > 1 {
                Picker("Take files that meet", selection: $rules.match) {
                    Text("all of these").tag(WatchRules.Match.all)
                    Text("any of these").tag(WatchRules.Match.any)
                }
                .fixedSize()
            }
            ForEach(rules.criteria.indices, id: \.self) { index in
                HStack {
                    Spacer().frame(width: 0)
                    CriterionEditor(criterion: $rules.criteria[index])
                    Spacer(minLength: 0)
                    Button {
                        rules.criteria.remove(at: index)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove this rule")
                }
            }
            Button("Add Rule") { rules.criteria.append(.starting(.kind)) }
                .controlSize(.small)
        }
        .padding(.top, 4)
    }
}

private struct CriterionEditor: View {
    @Binding var criterion: WatchCriterion

    var body: some View {
        HStack(spacing: 6) {
            Picker("Field", selection: field) {
                ForEach(WatchCriterion.Field.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            switch criterion {
            case .name(let test, let text):
                Picker("Test", selection: Binding(get: { test }, set: { criterion = .name($0, text) })) {
                    ForEach(TextTest.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                TextField("Text", text: Binding(get: { text }, set: { criterion = .name(test, $0) }))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
            case .fileExtension(let isOne, let list):
                isOrNot(Binding(get: { isOne }, set: { criterion = .fileExtension(is: $0, list) }))
                TextField("pdf, zip", text: Binding(get: { list }, set: { criterion = .fileExtension(is: isOne, $0) }))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
            case .kind(let isOne, let kind):
                isOrNot(Binding(get: { isOne }, set: { criterion = .kind(is: $0, kind) }))
                Picker("Kind", selection: Binding(get: { kind }, set: { criterion = .kind(is: isOne, $0) })) {
                    ForEach(FileKind.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            case .size(let larger, let bytes):
                Picker(
                    "Comparison",
                    selection: Binding(get: { larger }, set: { criterion = .size(larger: $0, bytes: bytes) })
                ) {
                    Text("larger than").tag(true)
                    Text("smaller than").tag(false)
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                TextField(
                    "MB",
                    value: Binding(
                        get: { Double(bytes) / 1_000_000 },
                        set: { criterion = .size(larger: larger, bytes: Int64(max(0, $0) * 1_000_000)) }),
                    format: .number
                )
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(width: 70)
                Text("MB").foregroundStyle(.secondary)
            case .screenshot(let isOne):
                isOrNot(Binding(get: { isOne }, set: { criterion = .screenshot($0) }))
                Text("a screenshot").foregroundStyle(.secondary)
            }
        }
    }

    private var field: Binding<WatchCriterion.Field> {
        Binding(
            get: { criterion.field },
            set: { if $0 != criterion.field { criterion = .starting($0) } })
    }

    private func isOrNot(_ isOne: Binding<Bool>) -> some View {
        Picker("Is", selection: isOne) {
            Text("is").tag(true)
            Text("is not").tag(false)
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .fixedSize()
    }
}

extension WatchCriterion.Field {
    var title: String {
        switch self {
        case .name: "Name"
        case .fileExtension: "Extension"
        case .kind: "Kind"
        case .size: "Size"
        case .screenshot: "Screenshot"
        }
    }
}

extension TextTest {
    var title: String {
        switch self {
        case .equals: "is"
        case .notEquals: "is not"
        case .contains: "contains"
        case .notContains: "doesn't contain"
        case .beginsWith: "begins with"
        case .endsWith: "ends with"
        }
    }
}

extension FileKind {
    var title: String {
        switch self {
        case .picture: "Picture"
        case .pdf: "PDF"
        case .video: "Video"
        case .audio: "Audio"
        case .document: "Document"
        case .archive: "Archive"
        case .text: "Text"
        case .folder: "Folder"
        case .application: "App"
        }
    }
}

extension WatchRules {
    /// One line for Settings: what the folder takes.
    var summary: String {
        if self == .screenshots { return "Takes new screenshots" }
        guard !criteria.isEmpty else { return "Takes every new file" }
        let parts = criteria.map(\.summary)
        let joined = criteria.count == 1 ? parts[0] : parts.joined(separator: match == .all ? " and " : " or ")
        return "Takes new files whose \(joined)"
    }
}

extension WatchCriterion {
    var summary: String {
        switch self {
        case .name(let test, let text): "name \(test.title) “\(text)”"
        case .fileExtension(let isOne, let list): "extension \(isOne ? "is" : "is not") \(list.isEmpty ? "none" : list)"
        case .kind(let isOne, let kind):
            "kind \(isOne ? "is" : "is not") \(kind == .pdf ? "PDF" : kind.title.lowercased())"
        case .size(let larger, let bytes):
            "size is \(larger ? "over" : "under") \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))"
        case .screenshot(let isOne): isOne ? "mark says screenshot" : "mark says not a screenshot"
        }
    }
}
