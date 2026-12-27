import SwiftUI

/// Top of Settings: your guythatlives.net account.
struct AccountSection: View {
    @Environment(AppState.self) private var state
    @State private var showSignIn = false
    @State private var showManage = false

    var body: some View {
        let account = state.account
        Section {
            if let u = account.user, account.isSignedIn {
                Button { showManage = true } label: {
                    HStack(spacing: 12) {
                        Avatar(name: u.displayName)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(u.displayName).foregroundStyle(Theme.ink)
                            Text(u.email ?? "Signed in").font(.caption).foregroundStyle(Theme.inkSoft)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.inkSoft.opacity(0.6))
                    }
                }
                .buttonStyle(.plain)
            } else {
                Button { showSignIn = true } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "person.crop.circle")
                            .font(.title2)
                            .foregroundStyle(Theme.ember)
                            .frame(width: 34, height: 34)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Sign in to guythatlives.net").foregroundStyle(Theme.ink)
                            Text("Keep online chats and games in sync with the website")
                                .font(.caption).foregroundStyle(Theme.inkSoft)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
            if let n = account.notice {
                Label(n, systemImage: "info.circle").font(.footnote).foregroundStyle(Theme.warn)
            }
            if account.needsUpdate {
                Label("The website has a newer app API. Update the app to get everything.", systemImage: "arrow.down.app")
                    .font(.footnote).foregroundStyle(Theme.warn)
            }
            if account.configStatus == .notLive {
                Label("Accounts aren't switched on on the website yet. Everything else works as before.", systemImage: "clock")
                    .font(.footnote).foregroundStyle(Theme.inkSoft)
            }
        } header: {
            Text("Account")
        }
        .sheet(isPresented: $showSignIn) { SignInSheet() }
        .sheet(isPresented: $showManage) { ManageAccountSheet() }
    }
}

struct Avatar: View {
    let name: String
    var size: CGFloat = 34
    var body: some View {
        Text(String(name.prefix(1)).uppercased())
            .font(.system(size: size * 0.45, weight: .semibold, design: .serif))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Circle().fill(Theme.userBubble))
    }
}

// MARK: - Sign in / sign up

struct SignInSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss

    enum Mode: String, CaseIterable { case signIn = "Sign in", signUp = "Create account" }
    @State private var mode: Mode = .signIn
    @State private var name = ""
    @State private var email = ""
    @State private var password = ""
    @State private var code = ""
    @State private var needsCode = false
    @State private var busy = false
    @State private var error: String?
    @FocusState private var focus: Field?
    enum Field { case name, email, password, code }

    private var canSubmit: Bool {
        guard !busy, email.contains("@"), !password.isEmpty else { return false }
        if mode == .signUp { return password.count >= 10 && !name.trimmingCharacters(in: .whitespaces).isEmpty }
        if needsCode { return code.trimmingCharacters(in: .whitespaces).count >= 6 }
        return true
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        TinyMark(size: 40)
                        Text(mode == .signIn ? "Welcome back" : "Make your account")
                            .font(Theme.wordmark(26)).foregroundStyle(Theme.ink)
                        Text("Your online chats and Carvus games stay in sync with guythatlives.net. Models on this phone keep working without an account.")
                            .font(.footnote).foregroundStyle(Theme.inkSoft)
                    }
                    .padding(.vertical, 6)
                    .listRowBackground(Color.clear)
                }
                if !needsCode {
                    Picker("", selection: $mode) {
                        ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                Section {
                    if mode == .signUp {
                        TextField("Name", text: $name)
                            .textContentType(.name)
                            .focused($focus, equals: .name)
                            .submitLabel(.next)
                            .onSubmit { focus = .email }
                    }
                    TextField("Email", text: $email)
                        .textContentType(.emailAddress)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focus, equals: .email)
                        .submitLabel(.next)
                        .onSubmit { focus = .password }
                        .disabled(needsCode)
                    SecureField(mode == .signUp ? "Password (10+ characters)" : "Password", text: $password)
                        .textContentType(mode == .signUp ? .newPassword : .password)
                        .focused($focus, equals: .password)
                        .submitLabel(.go)
                        .onSubmit { if canSubmit { submit() } }
                        .disabled(needsCode)
                    if needsCode {
                        TextField("6-digit code or recovery code", text: $code)
                            .textContentType(.oneTimeCode)
                            .keyboardType(.asciiCapable)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focus, equals: .code)
                            .onSubmit { if canSubmit { submit() } }
                    }
                } footer: {
                    if needsCode {
                        Text("Two-factor sign-in is on. Enter the code from your authenticator app.")
                    } else if mode == .signUp && !password.isEmpty && password.count < 10 {
                        Text("\(10 - password.count) more characters to go.")
                    }
                }
                if let error {
                    Section { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(Theme.warn).font(.footnote) }
                }
                Section {
                    Button(action: submit) {
                        HStack {
                            Spacer()
                            if busy { ProgressView() } else { Text(needsCode ? "Verify" : mode.rawValue).fontWeight(.semibold) }
                            Spacer()
                        }
                    }
                    .disabled(!canSubmit)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Backdrop(intensity: 0.6))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .onChange(of: mode) { _, _ in error = nil }
            .onAppear { focus = .email }
        }
        .interactiveDismissDisabled(busy)
    }

    private func submit() {
        guard canSubmit else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                if mode == .signUp {
                    try await state.account.signup(name: name.trimmingCharacters(in: .whitespaces), email: email.trimmingCharacters(in: .whitespaces), password: password)
                    dismiss()
                } else {
                    let r = try await state.account.login(email: email.trimmingCharacters(in: .whitespaces), password: password, code: needsCode ? code : nil)
                    if r == .needsCode {
                        needsCode = true
                        focus = .code
                    } else {
                        dismiss()
                    }
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

// MARK: - Manage account

struct ManageAccountSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var savingName = false
    @State private var currentPassword = ""
    @State private var newPassword = ""
    @State private var passwordMessage: String?
    @State private var passwordBusy = false
    @State private var confirmSignOut = false
    @State private var showDelete = false
    @State private var deletePassword = ""
    @State private var deleteCode = ""
    @State private var deleteError: String?
    @State private var deleting = false
    @State private var nameError: String?

    var body: some View {
        let account = state.account
        NavigationStack {
            Form {
                Section("Name") {
                    HStack {
                        TextField("Your name", text: $name).textContentType(.name)
                        if savingName { ProgressView() } else if name != (account.user?.name ?? "") && !name.trimmingCharacters(in: .whitespaces).isEmpty {
                            Button("Save") { saveName() }.fontWeight(.semibold)
                        }
                    }
                    if let nameError { Text(nameError).font(.footnote).foregroundStyle(Theme.warn) }
                    LabeledContent("Email", value: account.user?.email ?? "")
                }

                Section {
                    SecureField("Current password", text: $currentPassword).textContentType(.password)
                    SecureField("New password (10+ characters)", text: $newPassword).textContentType(.newPassword)
                    Button {
                        changePassword()
                    } label: {
                        if passwordBusy { ProgressView() } else { Text("Change password") }
                    }
                    .disabled(passwordBusy || currentPassword.isEmpty || newPassword.count < 10)
                    if let passwordMessage { Text(passwordMessage).font(.footnote).foregroundStyle(Theme.inkSoft) }
                } header: {
                    Text("Password")
                } footer: {
                    Text("Other devices and the website sign out when you change it.")
                }

                Section {
                    Button("Sign out") { confirmSignOut = true }
                        .foregroundStyle(Theme.ember)
                } footer: {
                    Text("Chats kept on this phone stay. Your account's chats and games stay safe on the website.")
                }

                Section {
                    Button("Delete account…", role: .destructive) { showDelete = true }
                } footer: {
                    Text("Deletes your account with all its chats and games, for good.")
                }
            }
            .navigationTitle("Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onAppear { name = account.user?.name ?? "" }
            .confirmationDialog("Sign out of guythatlives.net?", isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) {
                    Task { await state.account.logout(); dismiss() }
                }
            }
            .sheet(isPresented: $showDelete) { deleteSheet }
        }
    }

    private var deleteSheet: some View {
        NavigationStack {
            Form {
                Section {
                    Text("This deletes your account, every chat and every saved game on guythatlives.net. It can't be undone.")
                        .font(.subheadline).foregroundStyle(Theme.ink)
                }
                Section {
                    SecureField("Password", text: $deletePassword).textContentType(.password)
                    if state.account.user?.totpEnabled == true {
                        TextField("Two-factor code", text: $deleteCode).textContentType(.oneTimeCode).keyboardType(.asciiCapable)
                    }
                } footer: {
                    if let deleteError { Text(deleteError).foregroundStyle(Theme.warn) }
                }
                Section {
                    Button(role: .destructive) {
                        deleting = true
                        deleteError = nil
                        Task {
                            defer { deleting = false }
                            do {
                                try await state.account.deleteAccount(password: deletePassword, code: deleteCode)
                                showDelete = false
                                dismiss()
                            } catch { deleteError = error.localizedDescription }
                        }
                    } label: {
                        HStack { Spacer(); if deleting { ProgressView() } else { Text("Delete my account").fontWeight(.semibold) }; Spacer() }
                    }
                    .disabled(deletePassword.isEmpty || deleting)
                }
            }
            .navigationTitle("Delete account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { showDelete = false } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func saveName() {
        savingName = true
        nameError = nil
        Task {
            defer { savingName = false }
            do { try await state.account.updateName(name.trimmingCharacters(in: .whitespaces)) } catch { nameError = error.localizedDescription }
        }
    }

    private func changePassword() {
        passwordBusy = true
        passwordMessage = nil
        Task {
            defer { passwordBusy = false }
            do {
                try await state.account.changePassword(current: currentPassword, new: newPassword)
                currentPassword = ""; newPassword = ""
                passwordMessage = "Password changed. You're still signed in here."
            } catch { passwordMessage = error.localizedDescription }
        }
    }
}
