import MicroSIPCore
import SwiftUI

struct ContactsView: View {
    @Environment(PhoneState.self) private var phoneState
    @State private var searchText: String = ""
    @State private var editorDraft: ContactEditorDraft?

    var body: some View {
        VStack(spacing: 0) {
            // Search + Add Contact toolbar
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)

                    TextField("Search contacts…", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))

                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.75)
                )

                Button {
                    editorDraft = ContactEditorDraft()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 26, height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color(nsColor: .controlBackgroundColor))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                        )
                }
                .buttonStyle(.plain)
                .help("Add Contact")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            if phoneState.contacts.isEmpty {
                ContentUnavailableView {
                    Label(
                        searchText.isEmpty ? "No Contacts" : "No Matching Contacts",
                        systemImage: "person.2"
                    )
                } description: {
                    Text(
                        searchText.isEmpty
                            ? "Add frequent extensions or SIP URIs for quick dialing and caller ID."
                            : "Try a different name, number, or note."
                    )
                } actions: {
                    if searchText.isEmpty {
                        Button("Add Contact") {
                            editorDraft = ContactEditorDraft()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(phoneState.contacts) { contact in
                    ContactRow(
                        contact: contact,
                        onToggleStar: {
                            var updated = contact
                            updated.starred.toggle()
                            Task { await phoneState.addOrUpdateContact(updated) }
                        },
                        onCall: {
                            dial(contact)
                        },
                        onEdit: {
                            editorDraft = ContactEditorDraft(contact: contact)
                        },
                        onDelete: {
                            Task { await phoneState.deleteContact(id: contact.id) }
                        }
                    )
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        dial(contact)
                    }
                    .contextMenu {
                        Button {
                            dial(contact)
                        } label: {
                            Label("Call \(contact.number)", systemImage: "phone.fill")
                        }

                        Button {
                            editorDraft = ContactEditorDraft(contact: contact)
                        } label: {
                            Label("Edit Contact…", systemImage: "pencil")
                        }

                        Divider()

                        Button(role: .destructive) {
                            Task { await phoneState.deleteContact(id: contact.id) }
                        } label: {
                            Label("Delete Contact", systemImage: "trash")
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10))
                }
                .listStyle(.plain)
            }
        }
        .onChange(of: searchText) { _, newValue in
            Task { await phoneState.refreshContacts(search: newValue) }
        }
        .sheet(item: $editorDraft) { draft in
            ContactEditorSheet(draft: draft) { saved in
                Task { await phoneState.addOrUpdateContact(saved) }
            }
        }
    }

    private func dial(_ contact: ContactItem) {
        let target = contact.number.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return }
        phoneState.dialInput = target
        Task { await phoneState.dial(target) }
    }
}

private struct ContactRow: View {
    let contact: ContactItem
    let onToggleStar: () -> Void
    let onCall: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onToggleStar) {
                Image(systemName: contact.starred ? "star.fill" : "star")
                    .font(.system(size: 12))
                    .foregroundStyle(contact.starred ? Color.yellow : Color.secondary.opacity(0.55))
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .help(contact.starred ? "Unstar contact" : "Star contact")

            VStack(alignment: .leading, spacing: 2) {
                Text(contact.name.isEmpty ? contact.number : contact.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)

                HStack(spacing: 5) {
                    Text(contact.number)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if !contact.notes.isEmpty {
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Text(contact.notes)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
            }

            Spacer(minLength: 4)

            if isHovering {
                Button(action: onEdit) {
                    Image(systemName: "pencil")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .help("Edit contact")

                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                        .foregroundStyle(.red.opacity(0.85))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .help("Delete contact")
            }

            Button(action: onCall) {
                Image(systemName: "phone.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.green)
                    .frame(width: 26, height: 26)
                    .background(
                        Circle()
                            .fill(Color.green.opacity(0.12))
                    )
            }
            .buttonStyle(.plain)
            .help("Call \(contact.number)")
        }
        .padding(.vertical, 1)
        .onHover { hovering in
            isHovering = hovering
        }
    }
}

private struct ContactEditorDraft: Identifiable {
    let id = UUID()
    var contactID: Int64
    var name: String
    var number: String
    var notes: String
    var starred: Bool

    init() {
        self.contactID = 0
        self.name = ""
        self.number = ""
        self.notes = ""
        self.starred = false
    }

    init(contact: ContactItem) {
        self.contactID = contact.id
        self.name = contact.name
        self.number = contact.number
        self.notes = contact.notes
        self.starred = contact.starred
    }
}

private struct ContactEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var number: String
    @State private var notes: String
    @State private var starred: Bool

    private let contactID: Int64
    private let onSave: (ContactItem) -> Void

    init(draft: ContactEditorDraft, onSave: @escaping (ContactItem) -> Void) {
        self.contactID = draft.contactID
        _name = State(initialValue: draft.name)
        _number = State(initialValue: draft.number)
        _notes = State(initialValue: draft.notes)
        _starred = State(initialValue: draft.starred)
        self.onSave = onSave
    }

    private var canSave: Bool {
        !number.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(contactID == 0 ? "Add Contact" : "Edit Contact")
                .font(.headline)

            Form {
                TextField("Name", text: $name)
                TextField("Number or SIP URI", text: $number)
                    .font(.system(.body, design: .monospaced))
                TextField("Notes", text: $notes)
                Toggle("Favorite (Starred)", isOn: $starred)
            }
            .formStyle(.grouped)
            .scrollDisabled(true)

            HStack {
                Spacer()
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("Save") {
                    let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    let trimmedNumber = number.trimmingCharacters(in: .whitespacesAndNewlines)
                    let trimmedNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
                    let item = ContactItem(
                        id: contactID,
                        name: trimmedName.isEmpty ? trimmedNumber : trimmedName,
                        number: trimmedNumber,
                        notes: trimmedNotes,
                        starred: starred
                    )
                    onSave(item)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!canSave)
            }
        }
        .padding(16)
        .frame(width: 340)
    }
}
