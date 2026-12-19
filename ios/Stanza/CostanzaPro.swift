import AVFoundation
import NaturalLanguage
import SwiftUI

extension ProPlan {
    static let app = ProPlan(
        name: "Co-Stanza Pro", base: "com.heyitsmejosh.stanza.pro", firstVersion: "1.1.0", firstBuild: "202612182000",
        symbol: "text.quote",
        points: [("Hear any poem read aloud", "speaker.wave.2"),
                 ("Share a poem as a picture", "photo"),
                 ("Keep as many drafts as you like", "doc.on.doc")],
        alwaysFree: "Reading, writing, publishing, following, saving and one draft stay free.",
        privacy: URL(string: "https://costanza.jaybulb.com/privacy")!)
}

/// Under a poem: read it aloud, or share it as a picture.
struct PoemTools: View {
    let poem: Poem
    @ObservedObject private var pro = ProStore.shared
    @StateObject private var reader = Reader()
    @State private var picture: Image?

    var body: some View {
        HStack(spacing: 12) {
            Button { Task { if await pro.allows() { reader.toggle(poem) } } } label: {
                Label(reader.reading ? "Stop" : "Read aloud", systemImage: !pro.isPro ? "lock" : reader.reading ? "stop.fill" : "speaker.wave.2")
            }
            if pro.isPro, let picture {
                ShareLink(item: picture, preview: SharePreview(poem.title, image: picture)) { Label("Share as a picture", systemImage: "photo") }
            } else {
                Button { Task { _ = await pro.allows() } } label: { Label("Share as a picture", systemImage: pro.isPro ? "photo" : "lock") }
            }
        }
        .font(.subheadline)
        .buttonStyle(.bordered).buttonBorderShape(.capsule).tint(.secondary)
        .proPlans($pro.showingPlans)
        .task(id: pro.isPro) { if pro.isPro { picture = PoemPicture.draw(poem) } }
        .onDisappear { reader.stop() }
    }
}

/// Reads a poem with the system voice for its language, with a breath between stanzas. Nothing leaves the device.
@MainActor
final class Reader: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published private(set) var reading = false
    private let voice = AVSpeechSynthesizer()
    private var left = 0

    override init() { super.init(); voice.delegate = self }

    func toggle(_ poem: Poem) {
        if reading { return stop() }
        let language = NLLanguageRecognizer.dominantLanguage(for: poem.body)?.rawValue
        let parts = ([poem.title] + poem.body.components(separatedBy: "\n\n")).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        left = parts.count
        reading = left > 0
        for part in parts {
            let u = AVSpeechUtterance(string: part)
            u.rate = 0.44
            u.postUtteranceDelay = 0.7
            u.voice = language.flatMap { AVSpeechSynthesisVoice(language: $0) }   // nil is the system's own voice
            voice.speak(u)
        }
    }

    func stop() {
        voice.stopSpeaking(at: .immediate)
        reading = false
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in left -= 1; if left <= 0 { reading = false } }
    }
}

/// The poem on a white card, as tall as it needs to be.
struct PoemPicture: View {
    let poem: Poem

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(poem.title).font(.system(size: 30, weight: .bold))
            Text(poem.body).font(.system(size: 19)).lineSpacing(8)
            HStack(spacing: 8) {
                PixelAvatar(seed: poem.pen_name).frame(width: 24, height: 24).clipShape(RoundedRectangle(cornerRadius: 5))
                Text(poem.pen_name).font(.system(size: 15, weight: .medium))
                Spacer()
                Text("costanza.jaybulb.com").font(.system(size: 13)).foregroundStyle(.secondary)
            }
            .padding(.top, 12)
        }
        .padding(32)
        .frame(width: 440, alignment: .leading)
        .background(.white)
        .environment(\.colorScheme, .light)
    }

    @MainActor static func draw(_ poem: Poem) -> Image? {
        let r = ImageRenderer(content: PoemPicture(poem: poem))
        r.scale = 3
        return r.cgImage.map { Image(decorative: $0, scale: 3) }
    }
}

/// An unfinished poem, kept on this device only.
struct Draft: Codable, Identifiable {
    var id = UUID()
    var pen: String, title: String, text: String

    static func load() -> [Draft] {
        UserDefaults.standard.data(forKey: "drafts").flatMap { try? JSONDecoder().decode([Draft].self, from: $0) } ?? []
    }
    static func save(_ drafts: [Draft]) { UserDefaults.standard.set(try? JSONEncoder().encode(drafts), forKey: "drafts") }
}

/// In Write: keep this one for later, or open one you kept. One draft is free.
struct DraftsSection: View {
    @Binding var current: UUID?
    @Binding var pen: String
    @Binding var title: String
    @Binding var text: String
    @State private var drafts = Draft.load()
    @ObservedObject private var pro = ProStore.shared

    var body: some View {
        Section("Drafts") {
            Button("Keep as a draft") { Task { await keep() } }.disabled(title.isEmpty && text.isEmpty)
            ForEach(drafts) { d in
                Button { current = d.id; pen = d.pen; title = d.title; text = d.text } label: {
                    HStack {
                        Text(d.title.isEmpty ? "Untitled" : d.title)
                        Spacer()
                        if d.id == current { Image(systemName: "checkmark") }
                    }
                }
                .foregroundStyle(.primary)
                .contextMenu { Button("Delete draft", role: .destructive) { remove(d.id) } }
            }
            .onDelete { $0.map { drafts[$0].id }.forEach(remove) }
        }
        .proPlans($pro.showingPlans)
    }

    private func keep() async {
        if let i = drafts.firstIndex(where: { $0.id == current }) {
            drafts[i].pen = pen; drafts[i].title = title; drafts[i].text = text
        } else {
            if !drafts.isEmpty { guard await pro.allows() else { return } }
            let d = Draft(pen: pen, title: title, text: text)
            drafts.insert(d, at: 0); current = d.id
        }
        Draft.save(drafts)
    }

    private func remove(_ id: UUID) {
        drafts.removeAll { $0.id == id }
        Draft.save(drafts)
        if current == id { current = nil }
    }
}
