import SwiftUI
import UserNotifications

// MARK: - Care: feeding and cheering up the selected cat

struct CatCare: Codable, Equatable {
    /// 0–100. Empties over about a day.
    var fullness: Double = 80
    /// 0–100. Empties over about a day and a half.
    var joy: Double = 80
    var updatedAt = Date()
}

enum CareMood {
    case thriving, content, hungry, lonely, unwell

    var title: String {
        switch self {
        case .thriving: "Thriving"
        case .content: "Content"
        case .hungry: "Hungry"
        case .lonely: "Lonely"
        case .unwell: "Unwell"
        }
    }
    var color: Color {
        switch self {
        case .thriving: Theme.success
        case .content: Theme.text
        case .hungry, .lonely: Theme.warning
        case .unwell: Theme.rose
        }
    }
    /// Applied to XP from minigames and battles.
    var xpMultiplier: Double {
        switch self {
        case .thriving: 1.1
        case .content: 1
        case .hungry, .lonely: 0.6
        case .unwell: 0.3
        }
    }
    func message(_ name: String) -> String {
        switch self {
        case .thriving: "\(name) is well fed and happy: +10% XP from games and battles."
        case .content: "Keep \(name) fed and happy for bonus XP."
        case .hungry: "\(name)'s tummy is rumbling. Hungry cats earn less XP."
        case .lonely: "\(name) misses you. Play a game, pet them or give a treat."
        case .unwell: "\(name) needs food and some attention to feel better."
        }
    }
    var needsHelp: Bool { self == .hungry || self == .lonely || self == .unwell }
}

enum CatFood: String, CaseIterable, Identifiable {
    case milk, fish, treat
    var id: String { rawValue }
    var emoji: String {
        switch self {
        case .milk: "🥛"
        case .fish: "🐟"
        case .treat: "🍪"
        }
    }
    var title: String {
        switch self {
        case .milk: "Milk"
        case .fish: "Fish"
        case .treat: "Treat"
        }
    }
    var price: Int {
        switch self {
        case .milk: 2
        case .fish: 8
        case .treat: 15
        }
    }
    var fullness: Double {
        switch self {
        case .milk: 20
        case .fish: 45
        case .treat: 15
        }
    }
    var joy: Double {
        switch self {
        case .milk: 0
        case .fish: 5
        case .treat: 25
        }
    }
}

extension GameStore {
    static let fullnessPerHour = 100.0 / 24
    static let joyPerHour = 100.0 / 36
    /// Petting alone can only make a cat so happy; treats and games do the rest.
    static let pettingJoyCap = 60.0

    /// The cat's meters right now. Only the selected cat's meters drain over time.
    func careFor(_ id: UUID) -> CatCare {
        var c = data.care[id.uuidString] ?? CatCare(updatedAt: now)
        if id == activeCat?.id { Self.drain(&c, to: max(now, c.updatedAt)) }
        return c
    }

    func careMood(_ c: CatCare) -> CareMood {
        if c.fullness < 10 && c.joy < 10 { return .unwell }
        if c.fullness < 30 { return .hungry }
        if c.joy < 30 { return .lonely }
        if c.fullness >= 70 && c.joy >= 70 { return .thriving }
        return .content
    }

    /// For the Den tab badge.
    var activeNeedsCare: Bool {
        guard let id = activeCat?.id else { return false }
        return careMood(careFor(id)).needsHelp
    }

    enum FeedResult { case fed, full, tooPoor }

    func feed(_ food: CatFood) -> FeedResult {
        guard let id = activeCat?.id else { return .tooPoor }
        guard careFor(id).fullness < 95 else { return .full }
        guard spendCoins(food.price) else { return .tooPoor }
        changeCare(id) {
            $0.fullness += food.fullness
            $0.joy += food.joy
        }
        if markFirstFeed() {
            PushCenter.shared.askIfNeeded()   // a natural moment to offer reminders
        }
        CareReminders.reschedule(self)
        return .fed
    }

    /// A pet from the player: a little happier, up to a point.
    func pet() {
        record(.petCats)
        guard let id = activeCat?.id else { return }
        let joy = careFor(id).joy
        guard joy < Self.pettingJoyCap else { return }
        changeCare(id) { $0.joy = min(Self.pettingJoyCap, $0.joy + 2) }
    }

    func cheer(_ id: UUID, by amount: Double) {
        changeCare(id) { $0.joy += amount }
    }

    /// When the selected cat's fullness or happiness drops below `level`, if it will.
    func whenCare(below level: Double, hunger: Bool) -> Date? {
        guard let id = activeCat?.id else { return nil }
        let c = careFor(id)
        let value = hunger ? c.fullness : c.joy
        guard value > level else { return nil }
        let hours = (value - level) / (hunger ? Self.fullnessPerHour : Self.joyPerHour)
        return Date().addingTimeInterval(hours * 3600)
    }

    // MARK: Internals

    func startCare(_ id: UUID) {
        var c = data.care[id.uuidString] ?? CatCare()
        c.updatedAt = Date()
        writeCare(id, c, persist: false)
    }

    /// Stores the meters as they are now, so they stay put while another cat is selected.
    func freezeCare(_ id: UUID) {
        writeCare(id, careFor(id), persist: false)
    }

    private func changeCare(_ id: UUID, _ change: (inout CatCare) -> Void) {
        var c = careFor(id)
        c.updatedAt = Date()
        change(&c)
        c.fullness = min(100, max(0, c.fullness))
        c.joy = min(100, max(0, c.joy))
        writeCare(id, c)
    }

    private static func drain(_ c: inout CatCare, to t: Date) {
        let hours = max(0, t.timeIntervalSince(c.updatedAt)) / 3600
        c.fullness = max(0, c.fullness - hours * fullnessPerHour)
        c.joy = max(0, c.joy - hours * joyPerHour)
        c.updatedAt = t
    }
}

// MARK: - Reminder notifications (scheduled on the phone, no server)

@MainActor
enum CareReminders {
    private static let ids = ["care-hungry", "care-lonely", "care-egg", "care-challenges", "care-comeback", "care-comeback-long"]
    static let settingKey = "careReminders"

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: settingKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: settingKey) }
    }

    /// Clears our reminders while the player is in the app.
    static func clear() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }

    /// Plans the next reminders from the game's state. Called when the app goes to the
    /// background and after feeding.
    static func reschedule(_ store: GameStore) {
        clear()
        guard enabled, let cat = store.activeCat else { return }
        let name = cat.name
        var plan: [(id: String, date: Date, title: String, body: String, kind: String)] = []

        if let d = store.whenCare(below: 30, hunger: true) {
            plan.append(("care-hungry", d, "\(name) is getting hungry 🥛", "A bowl of milk would make \(name)'s day.", "care"))
        }
        if let d = store.whenCare(below: 30, hunger: false) {
            plan.append(("care-lonely", d, "\(name) misses you 💕", "Come back for a cuddle and a game.", "care"))
        }
        if let egg = store.eggs.filter({ !$0.isReady(Date()) }).min(by: { $0.readyAt < $1.readyAt }) {
            plan.append(("care-egg", egg.readyAt, "Your egg is ready to hatch 🥚", "Something is wiggling inside. Come and meet your new kitten!", "egg"))
        }
        if store.challenges.contains(where: { !$0.claimed }), !store.bonusClaimedToday,
           let evening = Calendar.current.date(bySettingHour: 19, minute: 0, second: 0, of: Date()),
           evening > Date().addingTimeInterval(3600) {
            plan.append(("care-challenges", evening, "Daily challenges are waiting ⭐", "Finish today's challenges for bonus coins before midnight.", "challenges"))
        }
        plan.append(("care-comeback", Date().addingTimeInterval(2 * 86400), "\(name) is waiting by the door 🐾",
                     "It's been a couple of days. Come say hi!", "care"))
        plan.append(("care-comeback-long", Date().addingTimeInterval(6 * 86400), "\(name) hasn't seen you in a while 😿",
                     "Your kitten would love a visit and a snack.", "care"))

        // No reminders at night, and never two within an hour of each other.
        var used: [Date] = []
        let center = UNUserNotificationCenter.current()
        for item in plan.map({ ($0.id, quiet($0.date), $0.title, $0.body, $0.kind) }).sorted(by: { $0.1 < $1.1 }) {
            guard !used.contains(where: { abs($0.timeIntervalSince(item.1)) < 3600 }) else { continue }
            used.append(item.1)
            let content = UNMutableNotificationContent()
            content.title = item.2
            content.body = item.3
            content.sound = .default
            content.userInfo = ["kind": item.4]
            content.threadIdentifier = "care"
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(60, item.1.timeIntervalSinceNow), repeats: false)
            center.add(UNNotificationRequest(identifier: item.0, content: content, trigger: trigger))
        }
    }

    /// Moves a time that falls between 9 pm and 9 am to 9 am.
    static func quiet(_ date: Date) -> Date {
        let cal = Calendar.current
        let hour = cal.component(.hour, from: date)
        guard hour >= 21 || hour < 9 else { return date }
        let day = hour >= 21 ? cal.date(byAdding: .day, value: 1, to: date)! : date
        return cal.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? date
    }
}

// MARK: - Den card

struct CareCard: View {
    @Environment(GameStore.self) private var store
    let cat: Cat
    @State private var bursts: [FoodBurst] = []

    var body: some View {
        let care = store.careFor(cat.id)
        let mood = store.careMood(care)
        Card {
            HStack(alignment: .firstTextBaseline) {
                Text("Care").font(Theme.font(17, .bold))
                Spacer()
                Text(mood.title).font(Theme.font(12, .heavy)).foregroundStyle(mood.color)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Capsule().fill(mood.color.opacity(0.12)))
            }
            meter("Full", icon: "fork.knife", value: care.fullness)
            meter("Happy", icon: "heart.fill", value: care.joy)
            Text(mood.message(cat.name)).font(Theme.font(12)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                ForEach(CatFood.allCases) { food in
                    Button { feed(food) } label: {
                        VStack(spacing: 3) {
                            Text(food.emoji).font(.system(size: 26))
                            Text(food.title).font(Theme.font(13, .bold))
                            HStack(spacing: 3) {
                                Image(systemName: "circle.fill").font(.system(size: 8)).foregroundStyle(Theme.warning)
                                Text("\(food.price)").font(Theme.font(12, .semibold)).monospacedDigit()
                            }
                            .foregroundStyle(Theme.muted)
                        }
                        .foregroundStyle(Theme.text)
                        .frame(maxWidth: .infinity, minHeight: 82)
                        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.cream))
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel("Give \(food.title.lowercased()), \(food.price) coins")
                }
            }
            .overlay {
                ZStack {
                    ForEach(bursts) { b in
                        Text(b.emoji).font(.system(size: 30))
                            .offset(x: b.x, y: b.rise ? -90 : 0)
                            .opacity(b.rise ? 0 : 1)
                    }
                }
                .allowsHitTesting(false)
            }
        }
    }

    private func meter(_ label: String, icon: String, value: Double) -> some View {
        let color = value < 30 ? Theme.warning : (value >= 70 ? Theme.success : Theme.rose)
        return HStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 12, weight: .bold)).foregroundStyle(color).frame(width: 18)
            StatBar(label: label, value: value, max: 100, trailing: "\(Int(value.rounded()))%", color: color)
        }
    }

    private func feed(_ food: CatFood) {
        switch store.feed(food) {
        case .fed:
            Haptics.tap(.soft)
            let b = FoodBurst(emoji: food.emoji, x: .random(in: -80...80))
            bursts.append(b)
            if bursts.count > 6 { bursts.removeFirst() }
            withAnimation(.easeOut(duration: 0.9)) {
                if let i = bursts.firstIndex(where: { $0.id == b.id }) { bursts[i].rise = true }
            }
            store.toast("\(cat.name) loved the \(food.title.lowercased())!")
        case .full:
            store.toast("\(cat.name) is full right now.")
        case .tooPoor:
            store.toast("Not enough coins. Play a game to earn some!")
        }
    }
}

private struct FoodBurst: Identifiable {
    let id = UUID()
    let emoji: String
    let x: CGFloat
    var rise = false
}

#if DEBUG
extension GameStore {
    func devSetCare(_ id: UUID, fullness: Double, joy: Double) {
        writeCare(id, CatCare(fullness: fullness, joy: joy, updatedAt: Date()))
    }
}
#endif
