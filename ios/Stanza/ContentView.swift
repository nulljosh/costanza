import AuthenticationServices
import SwiftUI

/// Four tabs: read, saved, write, settings. Signing in lives in Settings.
struct ContentView: View {
    enum Tab { case poems, saved, write, settings }

    @State private var store = Store()
    @State private var tab: Tab = UserDefaults.standard.bool(forKey: "openAccount") ? .settings : .poems  // `-openAccount YES`, for tests

    var body: some View {
        TabView(selection: $tab) {
            FeedView(store: store, saved: false)
                .environment(\.onScreen, tab == .poems)
                .tabItem { Label("Poems", systemImage: "text.quote") }.tag(Tab.poems)
            FeedView(store: store, saved: true)
                .environment(\.onScreen, tab == .saved)
                .tabItem { Label("Saved", systemImage: "bookmark") }.tag(Tab.saved)
            WriteTab(store: store) { tab = $0 }
                .environment(\.onScreen, tab == .write)
                .tabItem { Label("Write", systemImage: "square.and.pencil") }.tag(Tab.write)
            SettingsView(store: store)
                .tabItem { Label("Settings", systemImage: "gearshape") }.tag(Tab.settings)
        }
        .tint(.brandBlue)
        .task { await store.load() }
        .onChange(of: tab) { store.error = "" }  // a message belongs to the screen that caused it
    }
}

/// Tabs stay alive when hidden, and Pro's plans open on every view that offers them. Only the tab you can see offers them.
private struct OnScreenKey: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
    var onScreen: Bool { get { self[OnScreenKey.self] } set { self[OnScreenKey.self] = newValue } }
}

/// The poems: everyone's, the poets you follow, or the ones you saved.
struct FeedView: View {
    var store: Store
    let saved: Bool
    @State private var editing: Poem?
    @State private var path: [Route] = []
    @State private var query = ""
    @State private var following = false

    private var list: [Poem] {
        let base = saved ? store.shown.filter { store.saved.contains($0.id) }
            : following ? store.shown.filter { store.follows.contains($0.pen_name) } : store.shown
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return base }
        return base.filter { [$0.title, $0.pen_name, $0.body].contains { $0.lowercased().contains(q) } }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if !saved {
                    Picker("Show", selection: $following) { Text("Everyone").tag(false); Text("Following").tag(true) }
                        .pickerStyle(.segmented).labelsHidden()
                        .listRowSeparator(.hidden)
                }
                ForEach(list) { p in NavigationLink(value: Route.poem(p.id)) { PoemRow(poem: p) } }
            }
            .listStyle(.plain)
            .readingColumn()
            .overlay {
                if list.isEmpty {
                    if !query.isEmpty { ContentUnavailableView.search(text: query) }
                    else if saved { ContentUnavailableView("Nothing saved", systemImage: "bookmark", description: Text("Save a poem to read it again here.")) }
                    else if following { ContentUnavailableView("Nobody followed yet", systemImage: "person.2", description: Text(store.token == nil ? "Sign in under Settings, then follow a poet from their page." : "Follow a poet from their page and their new poems land here.")) }
                    else if !store.error.isEmpty { ContentUnavailableView("Could not load poems", systemImage: "wifi.slash", description: Text("Check your connection, then pull to try again.")) }
                    else { ContentUnavailableView("Nothing here yet", systemImage: "text.alignleft", description: Text("Write the first one.")) }
                }
            }
            .navigationTitle(saved ? "Saved" : "Co-Stanza")
            .searchable(text: $query, prompt: "Poems and poets")
            .navigationDestination(for: Route.self) { r in
                switch r {
                case .poem(let id):
                    if let p = store.poems.first(where: { $0.id == id }) { PoemView(poem: p, store: store) { editing = p } }
                case .author(let name): AuthorView(name: name, store: store)
                }
            }
            .refreshable { await store.load() }
            .onChange(of: store.poems.first?.id, initial: true) {
                // -shotPoem YES opens the newest poem, for store screenshots.
                guard !saved, path.isEmpty, let p = store.shown.first else { return }
                if UserDefaults.standard.bool(forKey: "shotPoem") { path = [.poem(p.id)] }
                if UserDefaults.standard.bool(forKey: "shotAuthor") { path = [.author(p.pen_name)] }
            }
            .sheet(item: $editing) { WriteView(store: store, editing: $0) }
        }
    }
}

/// Write, or the way to sign in first.
struct WriteTab: View {
    var store: Store
    var go: (ContentView.Tab) -> Void

    var body: some View {
        if store.token == nil {
            NavigationStack {
                ContentUnavailableView {
                    Label("Sign in to write", systemImage: "square.and.pencil")
                } description: {
                    Text("Reading is open to everyone. Publishing needs an account, so the poem stays yours to edit or delete.")
                } actions: {
                    Button("Sign in") { go(.settings) }.prominentGlass().controlSize(.large)
                }
                .navigationTitle("Write")
            }
        } else {
            WriteView(store: store) { go(.poems) }
        }
    }
}

enum Route: Hashable { case poem(String), author(String) }

extension Color { static let brandBlue = Color(red: 0.16, green: 0.44, blue: 0.82) } // brand #2a70d1

extension View {
    /// One centred column on iPad and Mac, like the poem page; a phone fills the width anyway.
    func readingColumn() -> some View { frame(maxWidth: 640).frame(maxWidth: .infinity) }

    /// The one prominent control gets tinted glass on iOS 26 and macOS 26; older systems the filled one.
    @ViewBuilder func prominentGlass() -> some View {
        if #available(iOS 26, macOS 26, *) { self.buttonStyle(.glassProminent) } else { self.buttonStyle(.borderedProminent).buttonBorderShape(.capsule) }
    }
}

/// When a poem went up, in words ("2 months ago"). Rows come as ISO 8601 or Postgres style
/// ("2026-09-09 17:36:57.461112+00"); the first 19 characters are always UTC wall time.
func ago(_ stamp: String) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
    f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let head = String(stamp.prefix(19)).replacingOccurrences(of: "T", with: " ")
    guard let d = f.date(from: head) else { return "" }
    return d.formatted(.relative(presentation: .named))
}

/// The opening stanza, at most four lines: what a reader decides on.
func opening(_ body: String) -> String {
    let stanza = body.components(separatedBy: "\n\n").first ?? body
    return stanza.split(separator: "\n", omittingEmptySubsequences: false).prefix(4).joined(separator: "\n")
}

struct Byline: View {
    let poem: Poem
    var size: CGFloat = 20
    var body: some View {
        HStack(spacing: 8) {
            PixelAvatar(seed: poem.pen_name).frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: size / 5))
            Text(poem.pen_name).fontWeight(.medium)
            Text("·").foregroundStyle(.tertiary)
            Text(ago(poem.created_at)).foregroundStyle(.secondary)
        }
        .font(.subheadline)
    }
}

struct PoemRow: View {
    let poem: Poem
    var byline = true
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if byline { Byline(poem: poem) } else { Text(ago(poem.created_at)).font(.subheadline).foregroundStyle(.secondary) }
            Text(poem.title).font(.title3.weight(.semibold))
            Text(opening(poem.body)).lineSpacing(4).foregroundStyle(.secondary).lineLimit(4)
        }
        .padding(.vertical, 12)
    }
}

struct PoemView: View {
    let poem: Poem
    var store: Store
    var edit: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingDelete = false
    @Environment(\.onScreen) private var onScreen

    private var mine: Bool { poem.user_id != nil && poem.user_id == store.userId }
    private var link: URL { URL(string: "https://costanza.jaybulb.com/app#/p/\(poem.id)")! }

    /// Reports go to a person who reads them and removes poems that break the rules within a day.
    private var reportURL: URL? {
        var c = URLComponents(string: "mailto:info@jaybulb.com")
        c?.queryItems = [.init(name: "subject", value: "Co-Stanza report: \(poem.id)"),
                         .init(name: "body", value: "What is wrong with \"\(poem.title)\" by \(poem.pen_name)?\n\n\(link.absoluteString)")]
        return c?.url
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(poem.title).font(.largeTitle.bold())
                NavigationLink(value: Route.author(poem.pen_name)) { Byline(poem: poem, size: 24) }
                    .buttonStyle(.plain)
                Text(poem.body).font(.title3).lineSpacing(8).padding(.top, 20).textSelection(.enabled)
                if onScreen { PoemTools(poem: poem).padding(.top, 28) }
                KudosRow(poem: poem, store: store).padding(.top, 12)
            }
            .frame(maxWidth: 560, alignment: .leading).padding(24)
            .frame(maxWidth: .infinity)
        }
        .toolbar {
            ToolbarItem {
                Button { store.toggleSaved(poem) } label: {
                    Label(store.saved.contains(poem.id) ? "Saved" : "Save", systemImage: store.saved.contains(poem.id) ? "bookmark.fill" : "bookmark")
                }
            }
            ToolbarItem { ShareLink(item: link, subject: Text(poem.title), message: Text("\(poem.title) by \(poem.pen_name)")) }
            ToolbarItem {
                Menu {
                    if mine {
                        Button("Edit", systemImage: "pencil") { edit() }
                        Button("Delete", systemImage: "trash", role: .destructive) { confirmingDelete = true }
                    } else {
                        if let url = reportURL { Link(destination: url) { Label("Report poem", systemImage: "flag") } }
                        Button("Hide poem", systemImage: "eye.slash") { store.hide(poem, author: false); dismiss() }
                        if poem.user_id != nil {
                            Button("Block author", systemImage: "hand.raised", role: .destructive) { store.hide(poem, author: true); dismiss() }
                        }
                    }
                } label: { Label("More", systemImage: "ellipsis") }
            }
        }
        .confirmationDialog("Delete this poem?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Task { if await store.delete(poem) { dismiss() } } }
        }
    }
}

struct WriteView: View {
    var store: Store
    var editing: Poem?
    var published: (() -> Void)?  // set in the Write tab, which has nothing to dismiss
    @Environment(\.dismiss) private var dismiss
    @Environment(\.onScreen) private var onScreen
    @AppStorage("pen") private var pen = ""
    @State private var title = ""
    @State private var text = ""
    @State private var draft: UUID?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                TextField("Pen name", text: $pen)
                TextField("Title", text: $title)
                Section {
                    TextEditor(text: $text).frame(minHeight: 260)
                } footer: { Text("A blank line starts a new stanza.") }
                if editing == nil, onScreen { DraftsSection(current: $draft, pen: $pen, title: $title, text: $text) }
                if !store.error.isEmpty { Text(store.error).foregroundStyle(.red) }
            }
            .navigationTitle(editing == nil ? "Write" : "Edit")
            .toolbar {
                if published == nil { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(editing == nil ? "Publish" : "Save") {
                        Task {
                            busy = true
                            let ok = if let editing { await store.update(editing, pen: pen, title: title, body: text) } else { await store.publish(pen: pen, title: title, body: text) }
                            if ok {
                                if let draft { Draft.save(Draft.load().filter { $0.id != draft }) }  // it is a poem now
                                if let published { title = ""; text = ""; draft = nil; published() } else { dismiss() }
                            }
                            busy = false
                        }
                    }
                    .disabled(busy || pen.isEmpty || title.isEmpty || text.isEmpty)
                }
            }
            .onAppear { if let editing { pen = editing.pen_name; title = editing.title; text = editing.body } }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 480)
        #endif
    }
}

/// Settings: your account, Pro, and the links people look for.
struct SettingsView: View {
    var store: Store
    @State private var confirmingDelete = false
    @State private var deletingAccount = false

    var body: some View {
        NavigationStack {
            Form {
                if store.token == nil {
                    SignInSections(store: store)
                } else {
                    Section("Account") {
                        Label("Signed in", systemImage: "checkmark.circle.fill")
                        Button("Sign out") { store.signOut() }
                        Button("Delete account", role: .destructive) { confirmingDelete = true }
                            .disabled(deletingAccount)
                        if !store.error.isEmpty { Text(store.error).foregroundStyle(.red) }
                    }
                }
                if ProStore.canSell {
                    Section { ProRow() } header: { Text("Co-Stanza Pro") } footer: { ProFooter() }
                }
                Section("About") {
                    Link(destination: URL(string: "https://costanza.jaybulb.com")!) { Label("Co-Stanza on the web", systemImage: "globe") }
                    Link(destination: URL(string: "https://costanza.jaybulb.com/privacy")!) { Label("Privacy", systemImage: "hand.raised") }
                    Link(destination: URL(string: "mailto:info@jaybulb.com?subject=Co-Stanza")!) { Label("Get help", systemImage: "envelope") }
                    LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Settings")
            .confirmationDialog("Delete account?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete account", role: .destructive) {
                    deletingAccount = true
                    Task { _ = await store.deleteAccount(); deletingAccount = false }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This permanently deletes your account and all your poems. This cannot be undone.")
            }
        }
    }
}

/// One thing to fill in and one thing to press: sign in or create an account, then Apple under it.
struct SignInSections: View {
    var store: Store
    @Environment(\.colorScheme) private var scheme
    @State private var creating = false
    @State private var email = ""
    @State private var password = ""
    @State private var busy = false
    @State private var appleNonce = ""

    private var ready: Bool { email.contains("@") && (creating ? password.count >= 8 : !password.isEmpty) && !busy }

    var body: some View {
        Section {
            Picker("Account", selection: $creating) { Text("Sign in").tag(false); Text("Create account").tag(true) }
                .pickerStyle(.segmented).labelsHidden()
                .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                .onChange(of: creating) { store.error = "" }
        }
        Section {
            TextField("Email", text: $email)
                .textContentType(.emailAddress).autocorrectionDisabled()
                #if os(iOS)
                .keyboardType(.emailAddress).textInputAutocapitalization(.never)
                #endif
            SecureField("Password", text: $password)
                .textContentType(creating ? .newPassword : .password)
                .onSubmit { if ready { submit() } }
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                if creating { Text("At least 8 characters. We email you a link to confirm.") }
                if !store.error.isEmpty { Text(store.error).foregroundStyle(.primary) }
            }
        }
        Section {
            VStack(spacing: 16) {
                Button(action: submit) {
                    Text(creating ? "Create account" : "Sign in").fontWeight(.semibold).frame(maxWidth: .infinity)
                }
                .prominentGlass().controlSize(.large).disabled(!ready)
                if !creating {
                    Button("Forgot password?") { Task { await store.forgot(email: email) } }
                        .buttonStyle(.borderless).font(.subheadline).disabled(!email.contains("@"))
                }
                HStack(spacing: 12) {
                    line
                    Text("or").font(.footnote).foregroundStyle(.secondary)
                    line
                }
                .accessibilityHidden(true)
                apple
                if store.hasSavedBiometricCredentials() {
                    Button { Task { await store.biometricLogin() } } label: { Label("Sign in with Face ID", systemImage: "faceid") }
                        .buttonStyle(.borderless)
                }
            }
            .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
        }
    }

    private var line: some View { Rectangle().fill(.quaternary).frame(height: 1) }

    private func submit() {
        busy = true
        Task {
            await store.signIn(email: email.trimmingCharacters(in: .whitespaces), password: password, signUp: creating)
            busy = false
        }
    }

    private var apple: some View {
        SignInWithAppleButton(.continue) { request in
            appleNonce = randomNonce()
            request.requestedScopes = [.email]
            request.nonce = sha256(appleNonce)
        } onCompletion: { result in
            if case .failure(let e) = result, (e as? ASAuthorizationError)?.code != .canceled {
                store.error = "Sign in with Apple isn't available on this device right now. Use email instead."
            }
            guard case .success(let auth) = result,
                  let cred = auth.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = cred.identityToken,
                  let idToken = String(data: tokenData, encoding: .utf8) else { return }
            Task { await store.signInWithApple(idToken: idToken, nonce: appleNonce) }
        }
        .signInWithAppleButtonStyle(scheme == .dark ? .white : .black)
        .id(scheme)  // the button reads its style once
        .frame(height: 48)
        .clipShape(Capsule())
    }
}

import CryptoKit

private func randomNonce(length: Int = 32) -> String {
    let chars = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._")
    var result = ""
    var remaining = length
    while remaining > 0 {
        var random: UInt8 = 0
        _ = SecRandomCopyBytes(kSecRandomDefault, 1, &random)
        if random < chars.count { result.append(chars[Int(random)]); remaining -= 1 }
    }
    return result
}

private func sha256(_ input: String) -> String {
    SHA256.hash(data: Data(input.utf8)).compactMap { String(format: "%02x", $0) }.joined()
}
