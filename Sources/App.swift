import SwiftUI
import AlarmKit
import AppIntents
import CoreMotion
import AVFoundation

let objectifPas = 50          // nombre de pas pour arrêter le réveil
let nombreSonneries = 10      // sonneries de secours
let ecartSonneries = 120.0    // secondes entre deux sonneries de secours
let delaiRelance = 8.0        // secondes avant de resonner après "Arrêter"

@main
struct ReveilMissionApp: App {
    var body: some Scene { WindowGroup { ContentView() } }
}

struct Meta: AlarmMetadata {}

// Bouton "Mission" sur l'écran du réveil : ouvre l'application
struct OuvrirMission: LiveActivityIntent {
    static var title: LocalizedStringResource = "Faire la mission"
    static var openAppWhenRun: Bool = true
    func perform() async throws -> some IntentResult { .result() }
}

// Bouton "Arrêter" : le réveil resonne quelques secondes après
struct Relancer: LiveActivityIntent {
    static var title: LocalizedStringResource = "Relancer le réveil"
    static var openAppWhenRun: Bool = true
    func perform() async throws -> some IntentResult {
        if let heure = Alarmes.heure, Date() >= heure {
            try? await Alarmes.ajouter(.now.addingTimeInterval(delaiRelance))
        }
        return .result()
    }
}

// Gestion des alarmes, utilisée par l'écran et par les boutons du réveil
enum Alarmes {
    static var heure: Date? {
        get { UserDefaults.standard.object(forKey: "heure") as? Date }
        set { UserDefaults.standard.set(newValue, forKey: "heure") }
    }

    static var ids: [UUID] {
        get { (UserDefaults.standard.stringArray(forKey: "ids") ?? []).compactMap(UUID.init) }
        set { UserDefaults.standard.set(newValue.map(\.uuidString), forKey: "ids") }
    }

    static func ajouter(_ date: Date) async throws {
        let alerte = AlarmPresentation.Alert(
            title: "Debout ! Fais ta mission",
            stopButton: AlarmButton(text: "Arrêter", textColor: .white, systemImageName: "stop.fill"),
            secondaryButton: AlarmButton(text: "Mission", textColor: .white, systemImageName: "figure.walk"),
            secondaryButtonBehavior: .custom)
        let attributs = AlarmAttributes<Meta>(
            presentation: AlarmPresentation(alert: alerte), tintColor: .red)
        let config = AlarmManager.AlarmConfiguration<Meta>.alarm(
            schedule: .fixed(date),
            attributes: attributs,
            stopIntent: Relancer(),
            secondaryIntent: OuvrirMission())
        let id = UUID()
        _ = try await AlarmManager.shared.schedule(id: id, configuration: config)
        ids.append(id)
    }

    static func supprimer(_ liste: [UUID]) {
        for id in liste {
            try? AlarmManager.shared.stop(id: id)
            try? AlarmManager.shared.cancel(id: id)
        }
        ids = ids.filter { !liste.contains($0) }
    }
}

@MainActor
final class Reveil: ObservableObject {
    @Published var heure: Date? = Alarmes.heure
    @Published var message = ""

    func programmer(_ date: Date) async {
        annuler()
        do {
            guard try await AlarmManager.shared.requestAuthorization() == .authorized else {
                message = "Autorise les alarmes dans Réglages."
                return
            }
            // Plusieurs alarmes de secours à la suite
            for i in 0..<nombreSonneries {
                try await Alarmes.ajouter(date.addingTimeInterval(Double(i) * ecartSonneries))
            }
            heure = date
            Alarmes.heure = date
            message = ""
        } catch {
            annuler()
            message = "Erreur : \(error.localizedDescription)"
        }
    }

    func annuler() {
        Alarmes.heure = nil
        heure = nil
        Alarmes.supprimer(Alarmes.ids)
    }
}

// Sirène jouée par l'application pendant la mission
enum Sirene {
    static var lecteur: AVAudioPlayer?

    static func demarrer() {
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        try? AVAudioSession.sharedInstance().setActive(true)
        if lecteur == nil { lecteur = try? AVAudioPlayer(data: son()) }
        lecteur?.numberOfLoops = -1
        lecteur?.play()
    }

    static func arreter() {
        lecteur?.stop()
        try? AVAudioSession.sharedInstance().setActive(false)
    }

    // Fabrique une seconde de sirène (fichier WAV)
    static func son() -> Data {
        let frequence = 44100
        var donnees = Data()
        func texte(_ t: String) { donnees.append(contentsOf: Array(t.utf8)) }
        func n32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { donnees.append(contentsOf: $0) } }
        func n16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { donnees.append(contentsOf: $0) } }
        texte("RIFF"); n32(36 + frequence * 2); texte("WAVE")
        texte("fmt "); n32(16); n16(1); n16(1); n32(frequence); n32(frequence * 2); n16(2); n16(16)
        texte("data"); n32(frequence * 2)
        for i in 0..<frequence {
            let note = (i / (frequence / 4)) % 2 == 0 ? 880.0 : 1320.0
            let valeur = sin(2 * Double.pi * note * Double(i) / Double(frequence))
            let echantillon = Int16(valeur * 30000)
            withUnsafeBytes(of: echantillon.littleEndian) { donnees.append(contentsOf: $0) }
        }
        return donnees
    }
}

struct ContentView: View {
    @StateObject private var reveil = Reveil()
    @State private var choix = Date()

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { contexte in
            if let heure = reveil.heure, contexte.date >= heure {
                MissionPas(terminer: { reveil.annuler() })
            } else {
                accueil
            }
        }
    }

    var accueil: some View {
        VStack(spacing: 24) {
            Text("Réveil Mission").font(.largeTitle.bold())
            if let heure = reveil.heure {
                Text("Réveil prévu à \(heure.formatted(date: .omitted, time: .shortened))")
                Button("Annuler", role: .destructive) { reveil.annuler() }
            } else {
                DatePicker("Heure", selection: $choix, displayedComponents: .hourAndMinute)
                    .datePickerStyle(.wheel).labelsHidden()
                Button("Programmer") {
                    let c = Calendar.current.dateComponents([.hour, .minute], from: choix)
                    if let date = Calendar.current.nextDate(after: .now, matching: c, matchingPolicy: .nextTime) {
                        Task { await reveil.programmer(date) }
                    }
                }.buttonStyle(.borderedProminent)
                Button("Test dans 1 minute") {
                    Task { await reveil.programmer(.now.addingTimeInterval(60)) }
                }
            }
            Text(reveil.message).foregroundStyle(.red)
        }.padding()
    }
}

struct MissionPas: View {
    let terminer: () -> Void
    @State private var pas = 0
    @State private var erreur = ""
    @State private var podometre = CMPedometer()

    var body: some View {
        VStack(spacing: 24) {
            Text("Marche !").font(.largeTitle.bold())
            Text("\(min(pas, objectifPas)) / \(objectifPas)").font(.system(size: 70, weight: .bold))
            ProgressView(value: Double(min(pas, objectifPas)), total: Double(objectifPas))
            Text("Garde le téléphone sur toi. Le compteur peut avoir quelques secondes de retard.")
                .multilineTextAlignment(.center)
            if !erreur.isEmpty {
                Text(erreur).foregroundStyle(.red)
                // Secours pour ne pas rester bloqué si le capteur ne marche pas
                Button("Arrêter le réveil", action: terminer)
            }
        }
        .padding()
        .task {
            // Tant que la mission dure, une seule alarme de sécurité, repoussée sans cesse.
            // Si l'application est fermée, elle sonne.
            while !Task.isCancelled && Alarmes.heure != nil {
                let anciennes = Alarmes.ids
                do {
                    try await Alarmes.ajouter(.now.addingTimeInterval(45))
                    Alarmes.supprimer(anciennes)
                } catch {}
                try? await Task.sleep(for: .seconds(20))
            }
        }
        .onAppear {
            Sirene.demarrer()
            guard CMPedometer.isStepCountingAvailable() else {
                erreur = "Compteur de pas indisponible."
                return
            }
            podometre.startUpdates(from: .now) { donnees, probleme in
                DispatchQueue.main.async {
                    if probleme != nil {
                        erreur = "Autorise « Mouvements et forme » dans Réglages."
                    } else if let n = donnees?.numberOfSteps.intValue {
                        pas = n
                        if n >= objectifPas {
                            podometre.stopUpdates()
                            terminer()
                        }
                    }
                }
            }
        }
        .onDisappear {
            podometre.stopUpdates()
            Sirene.arreter()
        }
    }
}
