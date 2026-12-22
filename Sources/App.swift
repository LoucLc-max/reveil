import SwiftUI
import AlarmKit
import AppIntents
import CoreMotion

let objectifPas = 50          // nombre de pas pour arrêter le réveil
let nombreSonneries = 10      // sonneries de secours
let ecartSonneries = 120.0    // secondes entre deux sonneries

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

@MainActor
final class Reveil: ObservableObject {
    @Published var heure: Date? = UserDefaults.standard.object(forKey: "heure") as? Date
    @Published var message = ""
    private var ids: [UUID] {
        get { (UserDefaults.standard.stringArray(forKey: "ids") ?? []).compactMap(UUID.init) }
        set { UserDefaults.standard.set(newValue.map(\.uuidString), forKey: "ids") }
    }

    func programmer(_ date: Date) async {
        annuler()
        do {
            guard try await AlarmManager.shared.requestAuthorization() == .authorized else {
                message = "Autorise les alarmes dans Réglages."
                return
            }
            let alerte = AlarmPresentation.Alert(
                title: "Debout ! Fais ta mission",
                stopButton: AlarmButton(text: "Arrêter", textColor: .white, systemImageName: "stop.fill"),
                secondaryButton: AlarmButton(text: "Mission", textColor: .white, systemImageName: "figure.walk"),
                secondaryButtonBehavior: .custom)
            let attributs = AlarmAttributes<Meta>(
                presentation: AlarmPresentation(alert: alerte), tintColor: .red)

            // Plusieurs alarmes à la suite : appuyer sur "Arrêter" ne suffit pas
            for i in 0..<nombreSonneries {
                let id = UUID()
                let config = AlarmManager.AlarmConfiguration<Meta>.alarm(
                    schedule: .fixed(date.addingTimeInterval(Double(i) * ecartSonneries)),
                    attributes: attributs,
                    secondaryIntent: OuvrirMission())
                _ = try await AlarmManager.shared.schedule(id: id, configuration: config)
                ids.append(id)
            }
            heure = date
            UserDefaults.standard.set(date, forKey: "heure")
            message = ""
        } catch {
            annuler()
            message = "Erreur : \(error.localizedDescription)"
        }
    }

    func annuler() {
        for id in ids {
            try? AlarmManager.shared.stop(id: id)
            try? AlarmManager.shared.cancel(id: id)
        }
        ids = []
        heure = nil
        UserDefaults.standard.removeObject(forKey: "heure")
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
    private let podometre = CMPedometer()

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
        .onAppear {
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
        .onDisappear { podometre.stopUpdates() }
    }
}
