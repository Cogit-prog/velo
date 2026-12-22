import Foundation

/// Unfinished-work memory: a task is written down when it starts and erased when it finishes. Work cut short by a stop or by the app quitting stays,
/// so Velo mentions it at the next launch and, on "continue", picks it up without repeating the steps already done.
enum Resume {
    struct Work: Codable { var text: String; var at: Date; var steps: [String]; var why: String }
    struct CrewWork: Codable { var title: String; var task: String }
    static let file = Config.dir.appendingPathComponent("unfinished.json")
    static let crewFile = Config.dir.appendingPathComponent("unfinished_crew.json")
    private static let lock = NSLock()

    static var pending: Work? {
        lock.lock(); defer { lock.unlock() }
        guard let w = try? JSONDecoder().decode(Work.self, from: Data(contentsOf: file)), Date().timeIntervalSince(w.at) < 3 * 86400 else { return nil }
        return w
    }
    private static func save(_ w: Work?) {
        lock.lock(); defer { lock.unlock() }
        if let w = w { try? JSONEncoder().encode(w).write(to: file) } else { try? FileManager.default.removeItem(at: file) }
    }
    /// Start a task (a resumed task inherits the steps already done)
    private static var stash: Work?      // unfinished work that was pending before the new utterance (restored if the new one turns out to be a question or small talk)
    static func begin(_ text: String, keep: [String] = []) { stash = keep.isEmpty ? pending : nil; save(Work(text: text, at: Date(), steps: keep, why: "Velo quit in the middle of it")) }
    static func step(_ line: String) { guard var w = pending else { return }; w.steps.append(line); save(w) }
    /// The task ended. Erase it if it finished or did nothing (a question or small talk); keep it with the reason if it was cut short.
    static func end(finished: Bool, why: String) {
        guard var w = pending else { return }
        if w.steps.isEmpty { save(stash) }                 // an utterance that did nothing (question, small talk): leave the earlier unfinished work as it was
        else if finished { save(nil) } else { w.why = why; save(w) }
        stash = nil
    }
    static func clear() { save(nil); crew = [] }

    /// The unfinished work, as named in a short command
    private static let topic = ["unfinishedwork", "unfinishedtask", "unfinishedjob", "whatyouweredoing", "whatyouwereworkingon", "whereyouleftoff", "whereweleftoff"]
    /// "continue", "resume", "pick up where you left off", "continue what you were doing"
    static func asksResume(_ text: String) -> Bool {
        let k = Routes.key(text.lowercased())
        if asksForget(text) { return false }
        // English: a bare "continue"/"resume" must be the whole utterance ("continue scrolling down" is an ordinary request)
        if text.count <= 45 {
            let fillers: Set<String> = ["please", "ok", "okay", "now", "velo", "hey", "yes", "and", "just", "then", "it", "that", "lets", "can", "you"]
            let core = Routes.words(text).filter { !fillers.contains($0) }.joined()
            if ["continue", "resume", "keepgoing", "carryon", "goon", "pickitbackup", "pickbackup", "finishwhatstarted"].contains(core) { return true }
            if (topic + ["pickupwhere", "finishwhatyoustarted"]).contains(where: { k.contains($0) }) { return true }
        }
        return false
    }
    /// "forget the unfinished work", "never mind the unfinished work"
    static func asksForget(_ text: String) -> Bool {
        let k = Routes.key(text.lowercased())
        return text.count <= 45 && topic.contains(where: { k.contains($0) }) && ["forget", "nevermind", "drop", "discard", "clear", "skip", "dontbother", "delete"].contains(where: { k.contains($0) })
    }
    /// The instruction handed to the brain to pick the work back up
    static func prompt(_ w: Work) -> String {
        "The task I gave you earlier was not finished (\(w.why)). Please pick it up and finish it.\nThe earlier task: «\(w.text)»\nSteps already done: " + (w.steps.isEmpty ? "none" : w.steps.suffix(12).joined(separator: " / "))
            + "\nLook at the screen first; do not repeat what is already done, only do what is left. Answer in the language of the earlier task (English by default)."
    }
    static func describe(_ w: Work) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US"); f.dateFormat = Calendar.current.isDateInToday(w.at) ? "h:mm a" : "MMM d, h:mm a"
        return "You have unfinished work (\(f.string(from: w.at)), stopped after \(w.steps.count) step\(w.steps.count == 1 ? "" : "s")): «\(w.text.count > 60 ? String(w.text.prefix(60)) + "…" : w.text)»\nSay «continue» and I'll finish the rest."
    }

    // ── Work the Crew left unfinished ──
    static var crew: [CrewWork] {
        get { (try? JSONDecoder().decode([CrewWork].self, from: Data(contentsOf: crewFile))) ?? [] }
        set { if newValue.isEmpty { try? FileManager.default.removeItem(at: crewFile) } else { try? JSONEncoder().encode(newValue).write(to: crewFile) } }
    }
    static func crewAdd(_ title: String, _ task: String) { lock.lock(); crew = crew.filter { $0.task != task } + [CrewWork(title: title, task: task)]; lock.unlock() }
    static func crewDone(_ task: String) { lock.lock(); crew = crew.filter { $0.task != task }; lock.unlock() }
}
