import DuckoCore
import SwiftUI

/// The profile's rows beyond the main card: the name's parts, work, other details, every email and phone with its
/// type, and the addresses. The main card holds the first email's and phone's text, so their rows here hold only the
/// type and Remove.
struct ProfileMoreDetails: View {
    @Binding var profile: ProfileInfo

    var body: some View {
        nameFields
        workFields
        otherFields
        emailRows
        phoneRows
        addressRows
    }

    // MARK: - Fields

    @ViewBuilder
    private var nameFields: some View {
        TextField("Prefix", text: $profile.namePrefix.orEmpty, prompt: Text("Optional"))
        TextField("Given Name", text: $profile.givenName.orEmpty, prompt: Text("Optional"))
            .accessibilityIdentifier("profile-given-name-field")
        TextField("Middle Name", text: $profile.middleName.orEmpty, prompt: Text("Optional"))
        TextField("Family Name", text: $profile.familyName.orEmpty, prompt: Text("Optional"))
            .accessibilityIdentifier("profile-family-name-field")
        TextField("Suffix", text: $profile.nameSuffix.orEmpty, prompt: Text("Optional"))
    }

    @ViewBuilder
    private var workFields: some View {
        TextField("Organization", text: $profile.organization.orEmpty, prompt: Text("Optional"))
            .accessibilityIdentifier("profile-org-field")
        TextField("Title", text: $profile.title.orEmpty, prompt: Text("Optional"))
            .accessibilityIdentifier("profile-title-field")
        TextField("Role", text: $profile.role.orEmpty, prompt: Text("Optional"))
    }

    @ViewBuilder
    private var otherFields: some View {
        TextField("Website", text: $profile.url.orEmpty, prompt: Text("Optional"))
        TextField("Birthday", text: $profile.birthday.orEmpty, prompt: Text("Optional"))
        TextField("Note", text: $profile.note.orEmpty, prompt: Text("Optional"))
    }

    // MARK: - Emails and Phones

    @ViewBuilder
    private var emailRows: some View {
        ForEach($profile.emails) { $email in
            let index = profile.emails.firstIndex { $0.id == email.id } ?? 0
            HStack {
                if index == 0 {
                    Text(email.address.isEmpty ? "Email" : email.address)
                        .singleLine()
                    Spacer()
                } else {
                    TextField("Email", text: $email.address, prompt: Text("Optional"))
                        .accessibilityIdentifier("profile-email-field-\(index)")
                }
                entryTypePicker($email.types)
                removeButton("Remove Email") { profile.emails.removeAll { $0.id == email.id } }
            }
        }
        addButton("Add Email") { profile.emails.append(ProfileInfo.EmailEntry()) }
    }

    @ViewBuilder
    private var phoneRows: some View {
        ForEach($profile.telephones) { $telephone in
            let index = profile.telephones.firstIndex { $0.id == telephone.id } ?? 0
            HStack {
                if index == 0 {
                    Text(telephone.number.isEmpty ? "Phone" : telephone.number)
                        .singleLine()
                    Spacer()
                } else {
                    TextField("Phone", text: $telephone.number, prompt: Text("Optional"))
                        .accessibilityIdentifier("profile-phone-field-\(index)")
                }
                entryTypePicker($telephone.types)
                removeButton("Remove Phone") { profile.telephones.removeAll { $0.id == telephone.id } }
            }
        }
        addButton("Add Phone") { profile.telephones.append(ProfileInfo.TelephoneEntry()) }
    }

    // MARK: - Addresses

    @ViewBuilder
    private var addressRows: some View {
        ForEach($profile.addresses) { $address in
            VStack(alignment: .leading) {
                HStack {
                    entryTypePicker($address.types)
                    Spacer()
                    removeButton("Remove Address") { profile.addresses.removeAll { $0.id == address.id } }
                }
                TextField("Street", text: $address.street.orEmpty)
                TextField("City", text: $address.locality.orEmpty)
                TextField("Region", text: $address.region.orEmpty)
                TextField("Postal Code", text: $address.postalCode.orEmpty)
                TextField("Country", text: $address.country.orEmpty)
            }
        }
        addButton("Add Address") { profile.addresses.append(ProfileInfo.AddressEntry()) }
    }

    // MARK: - Helpers

    private func entryTypePicker(_ types: Binding<[ProfileInfo.EntryType]>) -> some View {
        Picker("Type", selection: Binding(
            get: { types.wrappedValue.first },
            set: { newValue in
                types.wrappedValue = newValue.map { [$0] } ?? []
            }
        )) {
            Text("").tag(ProfileInfo.EntryType?.none)
            Text("Home").tag(ProfileInfo.EntryType?.some(.home))
            Text("Work").tag(ProfileInfo.EntryType?.some(.work))
        }
        .labelsHidden()
        .frame(width: 80)
    }

    private func removeButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: "minus.circle", role: .destructive, action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
    }

    private func addButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: "plus.circle", action: action)
            .buttonStyle(.borderless)
    }
}
