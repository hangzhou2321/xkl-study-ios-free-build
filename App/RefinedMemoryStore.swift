import Foundation
import Combine
import StudyCore
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

struct RefinedMemoryCourse: Decodable {
    struct Mark: Decodable {
        let field, text, color: String
        let location, start: Int?
        func isValid(question: String, answer: String) -> Bool {
            guard field == "q" || field == "a", !text.isEmpty,
                  ["red","yellow","both","blue","green","cyan","teal"].contains(color) else { return false }
            let s = field == "q" ? question : answer
            if let location {
                let source = s as NSString, length = text.utf16.count
                guard location >= 0, length <= source.length, location <= source.length - length else { return false }
                return source.substring(with: NSRange(location:location,length:length)) == text
            }
            if let start {
                let chars = Array(s.unicodeScalars)
                guard start >= 0, start < chars.count else { return false }
                return String(String.UnicodeScalarView(chars[start...])).hasPrefix(text)
            }
            return s.range(of:text,options:.literal) != nil
        }
    }
    struct Evidence: Decodable { let label, detail: String }
    struct Row: Decodable, Identifiable {
        let ref, q, a, kind, how, note: String
        let colors: [Mark]
        let core: [String]?
        let recognize, editKind: String?
        var id: String { ref }
    }
    struct Group: Decodable, Identifiable {
        let key, title, chapter: String
        let evidence: Evidence
        let rows: [Row]
        var id: String { key }
    }
    let subject, baseSHA256: String
    let cards: [Group]

    struct Supplement: Decodable {
        struct NewGroup: Decodable {
            let key, title, chapter: String
            let evidence: Evidence
        }
        struct Revision: Decodable {
            let ref, oldQ, oldA, q, a, source: String
            let recognize: String?

            func applied(to original: Row) throws -> Row {
                let reading = recognize ?? original.recognize
                guard ref == original.ref, oldQ == original.q, oldA == original.a,
                      q != oldQ || a != oldA || reading != original.recognize,
                      !source.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {
                    throw ExamError.invalid("精简修订与原问不一致。")
                }
                let colors = try original.colors.map { mark -> Mark in
                    if mark.isValid(question:q,answer:a) { return mark }
                    let field = (mark.field == "q" ? q : a) as NSString
                    let found = field.range(of:mark.text,options:.literal)
                    guard found.location != NSNotFound, found == field.range(of:mark.text,options:[.literal,.backwards]) else {
                        throw ExamError.invalid("精简修订的原书颜色不能唯一定位。")
                    }
                    return Mark(field:mark.field,text:mark.text,color:mark.color,location:found.location,start:nil)
                }
                return Row(ref:ref,q:q,a:a,kind:original.kind,how:original.how,note:original.note,colors:colors,
                           core:original.core,recognize:reading,editKind:original.editKind)
            }
        }
        struct Addition: Decodable {
            let group: String
            let row: Row
            let source: String?
        }
        let subject, baseSHA256: String
        let additions: [Addition]
        let revisions: [Revision]?
        let groups: [NewGroup]?
    }

    func validatedDeck(for expected: ConceptSubject) throws -> RecallDeck {
        let wanted = expected == .computer ? "计算机" : "电力系统"
        guard [.computer,.power].contains(expected), subject == wanted || subject == expected.rawValue,
              ExamContent.isHash(baseSHA256), !cards.isEmpty, cards.count <= 5000,
              Set(cards.map(\.key)).count == cards.count else { throw ExamError.invalid("新版精讲课程身份无效。") }
        let namespace = "refined-" + expected.rawValue
        var refs = Set<String>()
        var items = [RecallDeck.Item]()
        for g in cards {
            guard !g.key.isEmpty, !g.key.contains("#"), !g.title.isEmpty, !g.chapter.isEmpty,
                  !g.evidence.label.isEmpty, !g.rows.isEmpty else { throw ExamError.invalid("新版精讲卡组信息不完整。") }
            for r in g.rows {
                guard r.ref.hasPrefix(g.key + "#"), r.ref.count > g.key.count + 1, refs.insert(r.ref).inserted,
                      ["A","B","C"].contains(r.how), !r.kind.isEmpty,
                      r.colors.allSatisfy({ $0.isValid(question:r.q,answer:r.a) }),
                      (r.core ?? []).allSatisfy({ !$0.isEmpty && r.a.range(of:$0,options:.literal) != nil }) else {
                    throw ExamError.invalid("新版精讲小问或标记不能核对。")
                }
                items.append(.init(conceptID:namespace, conceptTitle:g.title,
                                   card:.init(id:namespace+":"+r.ref,prompt:r.q,answer:r.a)))
            }
        }
        let deck = RecallDeck(subject:expected, bankID:expected.bankID, cards:items)
        try deck.validate()
        return deck
    }
}

/// The published engine is always a successfully committed state. A content identity
/// mismatch is an explicit migration requirement, never permission to reset the learner.
@MainActor
final class RefinedMemoryStore: ObservableObject {
    struct Entry: Identifiable {
        let group: RefinedMemoryCourse.Group, row: RefinedMemoryCourse.Row, position: Int
        var id: String { row.ref }
    }
    private struct ReferenceScope: Decodable {
        let subject, courseSHA256: String
        let refs: [String]
    }
    private struct TeachingLayout: Decodable {
        let subject, courseSHA256: String
        let groups: [String]
        let chapterTitles: [String: String]?
    }
    private struct Disk: Codable {
        let format: String, subject: ConceptSubject, courseSHA256: String
        let record: ProfessionalRecallRecord
        var sprint: RefinedSprintState? = nil
        var sprintArchive: RefinedSprintState? = nil
    }
    private static let format = "refined-memory-pocket-v1"
    private static let sprintFormat = "refined-memory-sprint-v2"
    private static let pocketFiveFormat = "refined-memory-pocket-five-v3"
    let subject: ConceptSubject
    @Published private(set) var course: RefinedMemoryCourse?
    @Published private(set) var engine: ProfessionalRecallEngine?
    @Published private(set) var sprint: RefinedSprintState?
    @Published private(set) var blocked = false
    @Published var error: String?
    private(set) var entries: [Entry] = []
    private(set) var supplementRefs = Set<String>()
    private var index: [String:Int] = [:]
    private var teachingSlots: [UInt16]?
    private var courseSHA = "", committedSHA = ""
    private var sprintArchive: RefinedSprintState?
    private let fiveRepeats: Bool
    private let directory: URL, currentURL: URL
    private let writer: (Data, URL) throws -> Void
    private var namespace: String { "refined-" + subject.rawValue + ":" }

    init(subject: ConceptSubject, baseDirectory: URL? = nil, courseData: Data? = nil, supplementData: Data? = nil,
         recentSupplementData: Data? = nil,
         previousSupplementData: Data? = nil,
         earlierSupplementData: Data? = nil,
         oldestSupplementData: Data? = nil,
         wordingData: Data? = nil, referenceScopeData: Data? = nil,
         teachingLayoutData: Data? = nil,
         now: Date = Date(), useSprint: Bool = false, fiveRepeats: Bool = true,
         writer: @escaping (Data,URL) throws -> Void = DurableFile.write) {
        self.subject = subject; self.writer = writer; self.fiveRepeats = fiveRepeats
        let base = baseDirectory ?? FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
        self.directory = base.appendingPathComponent("RefinedMemory",isDirectory:true)
            .appendingPathComponent(subject.rawValue,isDirectory:true)
        self.currentURL = directory.appendingPathComponent("current.json")
        do {
            guard subject == .computer || subject == .power else { throw ExamError.invalid("本科目不使用新版精讲背卡。") }
            let raw: Data
            if let courseData { raw = courseData }
            else {
                guard let url = Bundle.main.url(forResource:subject.rawValue,withExtension:"json",subdirectory:"RefinedMemory")
                else { throw ExamError.invalid("本机安装包未包含该科新版精讲课程。") }
                raw = try Self.read(url,limit:16*1024*1024)
            }
            guard raw.count <= 16*1024*1024 else { throw ExamError.invalid("课程文件过大。") }
            let original = try JSONDecoder().decode(RefinedMemoryCourse.self,from:raw)
            let originalDeck = try original.validatedDeck(for:subject)
            let originalSHA = StudySHA256.hex(raw)
            courseSHA = originalSHA
            var parsed = original, deck = originalDeck, appendOrder = originalDeck
            var ordered = original.cards.flatMap { group in group.rows.map { (group,$0) } }
            var extra = supplementData
            var recent = recentSupplementData
            var previous = previousSupplementData
            var earlier = earlierSupplementData
            var oldest = oldestSupplementData
            var previousRegistries: [String:RecallDeck] = [:]
            if courseData == nil, extra == nil,
               let url = Bundle.main.url(forResource:subject.rawValue+"-additions",withExtension:"json",subdirectory:"RefinedMemory") {
                extra = try Self.read(url,limit:4*1024*1024)
            }
            if courseData == nil, previous == nil,
               let url = Bundle.main.url(forResource:subject.rawValue+"-previous-additions",withExtension:"json",subdirectory:"RefinedMemory") {
                previous = try Self.read(url,limit:4*1024*1024)
            }
            if courseData == nil, earlier == nil,
               let url = Bundle.main.url(forResource:subject.rawValue+"-earlier-additions",withExtension:"json",subdirectory:"RefinedMemory") {
                earlier = try Self.read(url,limit:4*1024*1024)
            }
            if courseData == nil, recent == nil,
               let url = Bundle.main.url(forResource:subject.rawValue+"-recent-additions",withExtension:"json",subdirectory:"RefinedMemory") {
                recent = try Self.read(url,limit:4*1024*1024)
            }
            if courseData == nil, oldest == nil,
               let url = Bundle.main.url(forResource:subject.rawValue+"-oldest-additions",withExtension:"json",subdirectory:"RefinedMemory") {
                oldest = try Self.read(url,limit:4*1024*1024)
            }
            guard [recent,previous,earlier,oldest].allSatisfy({ $0 == nil }) || extra != nil else {
                throw ExamError.invalid("缺少新版本增补课程。")
            }
            if let extra {
                let supplement = try JSONDecoder().decode(RefinedMemoryCourse.Supplement.self,from:extra)
                let revisions = supplement.revisions ?? []
                guard supplement.subject == subject.rawValue, supplement.baseSHA256 == originalSHA,
                      !supplement.additions.isEmpty || !revisions.isEmpty else { throw ExamError.invalid("增补小问与本机原课程不符。") }
                let sourceGroups = original.cards + (supplement.groups ?? []).map { group in
                    RefinedMemoryCourse.Group(key:group.key,title:group.title,chapter:group.chapter,evidence:group.evidence,rows:[])
                }
                guard Set(sourceGroups.map(\.key)).count == sourceGroups.count else {
                    throw ExamError.invalid("增补课程含重复卡组。")
                }
                let groups = Dictionary(uniqueKeysWithValues:sourceGroups.map { ($0.key,$0) })
                let additions = Dictionary(grouping:supplement.additions,by:\.group)
                guard additions.keys.allSatisfy({ groups[$0] != nil }) else { throw ExamError.invalid("增补小问的原卡组不存在。") }
                let unique = Set(revisions.map(\.ref))
                let available = Set(ordered.map { $0.1.ref }).union(supplement.additions.map { $0.row.ref })
                guard unique.count == revisions.count, unique.isSubset(of:available) else {
                    throw ExamError.invalid("精简修订含重复编号或找不到原问。")
                }
                let edits = Dictionary(uniqueKeysWithValues:revisions.map { ($0.ref,$0) })
                ordered = try sourceGroups.flatMap { group in
                    try group.rows.map { row -> (RefinedMemoryCourse.Group,RefinedMemoryCourse.Row) in
                        guard let edit = edits[row.ref] else { return (group,row) }
                        let display = try edit.applied(to:row)
                        let evidence = RefinedMemoryCourse.Evidence(label:"本次修订",detail:edit.source)
                        return (.init(key:group.key,title:group.title,chapter:group.chapter,evidence:evidence,rows:[display]),display)
                    } + (additions[group.key] ?? []).map { addition in
                        let edit = edits[addition.row.ref]
                        let display = try edit?.applied(to:addition.row) ?? addition.row
                        let source = RefinedMemoryCourse.Evidence(label:edit == nil ? "新增考点" : "本次修订",
                            detail:edit?.source ?? addition.source ?? "本次基础、强化增补。")
                        let displayGroup = RefinedMemoryCourse.Group(key:group.key,title:group.title,chapter:group.chapter,
                                                                     evidence:source,rows:[display])
                        return (displayGroup,display)
                    }
                }
                let displayed = Dictionary(grouping:ordered,by: { $0.0.key })
                parsed = RefinedMemoryCourse(subject:original.subject,baseSHA256:original.baseSHA256,cards:sourceGroups.map { group in
                    .init(key:group.key,title:group.title,chapter:group.chapter,evidence:group.evidence,
                          rows:(displayed[group.key] ?? []).map { $0.1 })
                })
                // Validate the whole catalogue (including old/new ref collisions) before assigning numeric slots.
                let merged = try parsed.validatedDeck(for:subject)
                let appended = supplement.additions.map { value -> RecallDeck.Item in
                    let row = value.row
                    return .init(conceptID:"refined-"+subject.rawValue,conceptTitle:groups[value.group]?.title ?? "",
                                 card:.init(id:namespace+row.ref,prompt:row.q,answer:row.a))
                }
                appendOrder = RecallDeck(subject:subject,bankID:originalDeck.bankID,cards:originalDeck.cards+appended)
                let stableItems = Dictionary(uniqueKeysWithValues:appendOrder.cards.map { ($0.id,$0) })
                deck = RecallDeck(subject:subject,bankID:originalDeck.bankID,cards:merged.cards.compactMap { stableItems[$0.id] })
                for prior in [recent,previous,earlier,oldest].compactMap({ $0 }) {
                    let count = try Self.validatePrevious(prior, current:extra, subject:subject, base:originalSHA,
                                                          revisionRefs:unique)
                    previousRegistries[StudySHA256.hex(prior)] = RecallDeck(subject:subject,bankID:originalDeck.bankID,
                        cards:originalDeck.cards + appended.prefix(count))
                }
                supplementRefs = Set(supplement.additions.map { $0.row.ref }).union(unique)
                courseSHA = StudySHA256.hex(extra)
            }
            var wording = wordingData
            if courseData == nil, wording == nil,
               let url = Bundle.main.url(forResource:subject.rawValue+"-wording",withExtension:"json",subdirectory:"RefinedMemory") {
                wording = try Self.read(url,limit:4*1024*1024)
            }
            if let wording {
                // These edits clarify existing prompts. A learner's proven slot, grade, and due date
                // belong to that prompt and must not change when textbook wording becomes more precise.
                let patch = try JSONDecoder().decode(RefinedMemoryCourse.Supplement.self,from:wording)
                let fixes = patch.revisions ?? []
                let refs = Set(fixes.map(\.ref))
                guard patch.subject == subject.rawValue, patch.baseSHA256 == courseSHA, patch.additions.isEmpty,
                      patch.groups?.isEmpty ?? true, !fixes.isEmpty, refs.count == fixes.count,
                      refs.isSubset(of:Set(ordered.map { $0.1.ref })) else {
                    throw ExamError.invalid("卡面修订与本机课程不匹配。")
                }
                let byRef = Dictionary(uniqueKeysWithValues:fixes.map { ($0.ref,$0) })
                ordered = try ordered.map { group, row in
                    guard let edit = byRef[row.ref] else { return (group,row) }
                    let display = try edit.applied(to:row)
                    let evidence = RefinedMemoryCourse.Evidence(label:"本次修订",detail:edit.source)
                    return (.init(key:group.key,title:group.title,chapter:group.chapter,evidence:evidence,rows:[display]),display)
                }
                let rowsByGroup = Dictionary(grouping:ordered,by: { $0.0.key })
                parsed = RefinedMemoryCourse(subject:parsed.subject,baseSHA256:parsed.baseSHA256,cards:parsed.cards.map { group in
                    .init(key:group.key,title:group.title,chapter:group.chapter,evidence:group.evidence,
                          rows:(rowsByGroup[group.key] ?? []).map { $0.1 })
                })
                _ = try parsed.validatedDeck(for:subject)
                supplementRefs.formUnion(refs)
            }
            var layoutData = teachingLayoutData
            if courseData == nil, layoutData == nil,
               let url = Bundle.main.url(forResource:subject.rawValue+"-teaching-layout",withExtension:"json",subdirectory:"RefinedMemory") {
                layoutData = try Self.read(url,limit:1_048_576)
            }
            if let layoutData {
                let layout = try JSONDecoder().decode(TeachingLayout.self,from:layoutData)
                let groups = Dictionary(uniqueKeysWithValues:parsed.cards.map { ($0.key,$0) })
                let chapterTitles = layout.chapterTitles ?? [:]
                guard layout.subject == subject.rawValue, layout.courseSHA256 == courseSHA,
                      layout.groups.count == groups.count, Set(layout.groups) == Set(groups.keys),
                      Set(chapterTitles.keys).isSubset(of:Set(groups.keys)),
                      chapterTitles.values.allSatisfy({ !$0.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }) else {
                    throw ExamError.invalid("教学顺序与本机课程不匹配。")
                }
                let rowsByGroup = Dictionary(grouping:ordered,by: { $0.0.key })
                ordered = layout.groups.flatMap { key in
                    (rowsByGroup[key] ?? []).map { group,row in
                        (.init(key:group.key,title:group.title,chapter:chapterTitles[key] ?? group.chapter,
                               evidence:group.evidence,rows:group.rows),row)
                    }
                }
                parsed = RefinedMemoryCourse(subject:parsed.subject,baseSHA256:parsed.baseSHA256,
                    cards:layout.groups.compactMap { key in
                        groups[key].map { group in
                            .init(key:key,title:group.title,chapter:chapterTitles[key] ?? group.chapter,
                                  evidence:group.evidence,rows:group.rows)
                        }
                    })
            }
            // The teaching order is independent of the persisted slot registry.
            let teachingIDs = ordered.map { namespace+$0.1.ref }
            var scopeData = referenceScopeData
            if courseData == nil, scopeData == nil,
               let url = Bundle.main.url(forResource:subject.rawValue+"-reference-scope",withExtension:"json",subdirectory:"RefinedMemory") {
                scopeData = try Self.read(url,limit:1_048_576)
            }
            if let scopeData {
                let scope = try JSONDecoder().decode(ReferenceScope.self,from:scopeData)
                let refs = Set(scope.refs)
                guard scope.subject == subject.rawValue, scope.courseSHA256 == courseSHA,
                      refs.count == scope.refs.count,
                      refs.isSubset(of:Set(ordered.map { $0.1.ref })) else {
                    throw ExamError.invalid("参考内容目录与本机课程不符。")
                }
                ordered.removeAll { refs.contains($0.1.ref) }
                let grouped = Dictionary(grouping:ordered,by: { $0.0.key })
                parsed = RefinedMemoryCourse(subject:parsed.subject,baseSHA256:parsed.baseSHA256,
                    cards:parsed.cards.compactMap { group in
                        grouped[group.key].map {
                            .init(key:group.key,title:group.title,chapter:group.chapter,evidence:group.evidence,rows:$0.map { $0.1 })
                        }
                    })
                _ = try parsed.validatedDeck(for:subject)
                supplementRefs.subtract(refs)
            }
            let activeIDs = Set(ordered.map { namespace+$0.1.ref })
            let activeTeachingIDs = teachingIDs.filter { activeIDs.contains($0) }
            let learningDeck = RecallDeck(subject:subject,bankID:deck.bankID,cards:deck.cards.filter { activeIDs.contains($0.id) })
            let activeAppendOrder = RecallDeck(subject:subject,bankID:deck.bankID,cards:appendOrder.cards.filter { activeIDs.contains($0.id) })
            entries = ordered.enumerated()
                .map { Entry(group:$0.element.0,row:$0.element.1,position:$0.offset+1) }
            index = Dictionary(uniqueKeysWithValues:entries.enumerated().map { (namespace+$0.element.id,$0.offset) })
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
            guard (try directory.resourceValues(forKeys:[.isSymbolicLinkKey])).isSymbolicLink != true,
                  (try directory.deletingLastPathComponent().resourceValues(forKeys:[.isSymbolicLinkKey])).isSymbolicLink != true
            else { throw ExamError.invalid("精讲数据目录无效。") }
            // Main-actor stores share a process; every later commit also re-reads the file for stale writers.
            let names = try FileManager.default.contentsOfDirectory(atPath:directory.path)
            if names.contains(currentURL.lastPathComponent) {
                let existing = try Self.read(currentURL)
                let saved = try JSONDecoder().decode(Disk.self,from:existing)
                let format = saved.sprintArchive != nil ? Self.pocketFiveFormat : saved.sprint != nil ? Self.sprintFormat : Self.format
                guard saved.subject == subject, saved.format == format, saved.sprint == nil || saved.sprintArchive == nil else {
                    throw ExamError.invalid("现有新版精讲记录与课程不匹配；原记录已保留。")
                }
                let sameCourse = saved.courseSHA256 == courseSHA
                let oldDeck: RecallDeck
                if sameCourse { oldDeck = deck }
                else if extra != nil, saved.courseSHA256 == originalSHA { oldDeck = originalDeck }
                else if let prior = previousRegistries[saved.courseSHA256] { oldDeck = prior }
                else { throw ExamError.invalid("现有新版精讲记录与课程不匹配；原记录已保留。") }
                let savedDeck = try Self.inSavedOrder(oldDeck,record:saved.record)
                let updated = try ProfessionalRecallEngine(deck:savedDeck,record:saved.record)
                var sprintState = saved.sprint
                try sprintState?.validate(ids:Set(saved.record.cardIDs))
                sprintArchive = saved.sprintArchive
                try sprintArchive?.validate(ids:Set(saved.record.cardIDs))
                let changedScope = scopeData != nil && Set(updated.activeCardIDs) != activeIDs
                if !sameCourse || changedScope {
                    try updated.reconcile(to:activeAppendOrder,retaining:appendOrder.cards,now:now)
                    sprintState?.restrictQueue(to:activeIDs)
                }
                let returningToPocket = !useSprint && fiveRepeats && sprintState != nil
                if returningToPocket, let activeSprint=sprintState {
                    let transfer=try activeSprint.pocketProjection(legacy:updated,asOf:now)
                    try updated.importRefinedSchedule(transfer.values,resume:transfer.resume,now:now)
                    sprintArchive=saved.sprint
                    sprintState=nil
                    _ = try ProfessionalRecallEngine(deck:updated.deck,record:updated.record)
                }
                if !sameCourse || changedScope || returningToPocket {
                    let label = returningToPocket ? "before-pocket-five-" : sameCourse ? "before-scope-" : "before-additions-"
                    let backup = directory.appendingPathComponent(label+StudySHA256.hex(existing)+".json")
                    if !names.contains(backup.lastPathComponent) { try writer(existing,backup) }
                    guard try Self.read(backup) == existing, try Self.read(currentURL) == existing else {
                        throw ExamError.invalid("调整课程前的精讲记录未能核对。")
                    }
                    let bytes = try encode(updated.record,sprint:sprintState)
                    try replaceCurrent(with:bytes,previous:existing)
                    committedSHA = StudySHA256.hex(bytes)
                } else { committedSHA = StudySHA256.hex(existing) }
                if sprintState == nil, useSprint, sprintArchive == nil {
                    sprintState = try RefinedSprintState(legacy:updated,ids:activeTeachingIDs,now:now)
                }
                sprint = sprintState
                engine = updated
            } else {
                guard names.isEmpty else { throw ExamError.invalid("已有新版学习目录但缺少完整记录，未新建或覆盖。") }
                let fresh = try ProfessionalRecallEngine.fresh(deck:deck,now:now)
                if activeIDs.count != deck.cards.count {
                    try fresh.reconcile(to:learningDeck,retaining:deck.cards,now:now)
                }
                let bytes = try encode(fresh.record)
                try writer(bytes,currentURL)
                guard try Self.read(currentURL) == bytes else { throw ExamError.invalid("新版初始记录写后核验失败。") }
                committedSHA = StudySHA256.hex(bytes)
                if useSprint { sprint = try RefinedSprintState(legacy:fresh,ids:activeTeachingIDs,now:now) }
                engine = fresh
            }
            if let slots = engine?.record.cardIDs, slots != teachingIDs {
                let byID = Dictionary(uniqueKeysWithValues:slots.enumerated().map { ($0.element,UInt16($0.offset)) })
                teachingSlots = try teachingIDs.map { id in
                    guard let slot = byID[id] else { throw ExamError.invalid("原学习记录和教学小问不能对应。") }
                    return slot
                }
            }
            course = parsed
        } catch {
            self.error = error.localizedDescription; blocked = true
        }
    }
    var presentation: ProfessionalRecallPresentation? {
        if let sprint { return sprint.presentation }
        return engine?.record.presentation
    }
    var current: Entry? {
        guard let id = presentation?.cardID, let n = index[id] else { return nil }
        return entries[n]
    }
    var familiarRefs: Set<String> {
        if let sprint { return Set(entries.lazy.filter { sprint.cards[self.namespace+$0.id]?.familiar == true }.map(\.id)) }
        guard let engine else { return [] }
        return Set(engine.familiarCardIndices.compactMap { slot in
            index[engine.record.cardIDs[slot]].map { entries[$0].id }
        })
    }
    var firstPassRemaining: Int {
        if let sprint { return entries.count - entries.lazy.filter { sprint.cards[self.namespace+$0.id] != nil }.count }
        guard let engine else { return 0 }
        if sprintArchive != nil, let stats=try? engine.stats(on:UInt32(ConceptCalendar.studyDay(Date()))) { return stats.unintroduced }
        let done = Set(engine.record.attempts.map(\.cardID))
        let familiar = familiarRefs
        return entries.reduce(0) { $0 + (familiar.contains($1.id) || done.contains(namespace+$1.id) ? 0 : 1) }
    }
    var canPostpone: Bool { sprint.map { $0.queue.count > 1 } ?? engine?.canPostpone ?? false }
    var isSupplementalRound: Bool { sprint?.supplemental ?? false }
    var usesSprint: Bool { sprint != nil }
    private var orderedIDs: [String] { entries.map { namespace+$0.id } }
    func supplementCount(on now: Date) -> Int {
        guard let sprint, sprint.queue.isEmpty else { return 0 }
        return sprint.supplementCandidates(ids:orderedIDs,now:now).count
    }
    func firstGradedCount(on date: Date, calendar: Calendar) -> Int {
        let allowed = Set(orderedIDs)
        var first: [String: Date] = [:]
        for attempt in engine?.record.attempts ?? [] where allowed.contains(attempt.cardID) {
            first[attempt.cardID] = min(first[attempt.cardID] ?? attempt.at,attempt.at)
        }
        for attempt in sprint?.attempts ?? [] where attempt.firstPass && allowed.contains(attempt.cardID) {
            first[attempt.cardID] = attempt.at
        }
        for attempt in sprintArchive?.attempts ?? [] where attempt.firstPass && allowed.contains(attempt.cardID) {
            first[attempt.cardID] = min(first[attempt.cardID] ?? attempt.at,attempt.at)
        }
        return first.values.filter { calendar.isDate($0,inSameDayAs:date) }.count
    }
    func stats(on date: Date = Date()) -> ProfessionalRecallStats? {
        guard let day = try? UInt32(ConceptCalendar.studyDay(date)), let engine else { return nil }
        guard let sprint else {
            guard let stats=try? engine.stats(on:day) else { return nil }
            guard let archived=sprintArchive else { return stats }
            let recalled=archived.attempts.filter(\.remembered).count
            return .init(total:stats.total,introduced:stats.introduced,unintroduced:stats.unintroduced,due:stats.due,
                firstKnown:stats.firstKnown,scheduled:stats.scheduled,recalled:stats.recalled+recalled,
                forgotten:stats.forgotten+archived.attempts.count-recalled,
                legacyRemembered:stats.legacyRemembered,legacyForgotten:stats.legacyForgotten)
        }
        let active = orderedIDs.compactMap { sprint.cards[$0] }
        let scheduled: [UInt32] = active.compactMap { $0.familiar ? nil : $0.due }
        let due = scheduled.filter { $0 <= day }.count
        let firstKnown = active.filter { !$0.familiar && $0.due == nil }.count
        let recalled = engine.record.attempts.filter(\.remembered).count + sprint.attempts.filter(\.remembered).count
        let attempts = engine.record.attempts.count + sprint.attempts.count
        let history = engine.record.migration.cards
        let legacyRemembered = history.reduce(0) { $0 + $1.prior.remembered }
        let legacyForgotten = history.reduce(0) { $0 + $1.prior.forgotten }
        return ProfessionalRecallStats(total:entries.count,introduced:active.count,unintroduced:entries.count-active.count,
            due:due,firstKnown:firstKnown,scheduled:scheduled.count,recalled:recalled,forgotten:attempts-recalled,
            legacyRemembered:legacyRemembered,legacyForgotten:legacyForgotten)
    }

    private static func inSavedOrder(_ catalogue:RecallDeck, record:ProfessionalRecallRecord) throws -> RecallDeck {
        let byID = Dictionary(uniqueKeysWithValues:catalogue.cards.map { ($0.id,$0) })
        guard record.cardIDs.count == byID.count, Set(record.cardIDs) == Set(byID.keys) else {
            throw ExamError.invalid("原学习记录与对应版本的全部小问不一致。")
        }
        return RecallDeck(subject:catalogue.subject,bankID:catalogue.bankID,cards:record.cardIDs.compactMap { byID[$0] })
    }

    private static func validatePrevious(_ previous:Data, current:Data, subject:ConceptSubject, base:String,
                                         revisionRefs:Set<String>) throws -> Int {
        // Compare entire private rows, including any provenance fields unknown to this binary.
        // Formatting is immaterial here. The saved journal must separately match the exact
        // hash of the previous resource, and its stable slot sequence is verified on restore.
        let document = try JSONDecoder().decode(RefinedMemoryCourse.Supplement.self,from:previous)
        guard document.subject == subject.rawValue, document.baseSHA256 == base,
              !(document.additions.isEmpty && (document.revisions ?? []).isEmpty),
              Set((document.revisions ?? []).map(\.ref)).isSubset(of:revisionRefs),
              let before = try JSONSerialization.jsonObject(with:previous) as? [String:Any],
              let after = try JSONSerialization.jsonObject(with:current) as? [String:Any],
              let old = before["additions"] as? [NSDictionary], let next = after["additions"] as? [NSDictionary],
              next.starts(with:old,by:{ $0.isEqual($1) }) else {
            throw ExamError.invalid("上版增补与本版原有小问不逐项相符。")
        }
        return old.count
    }

    private static func read(_ url:URL, limit:Int = 128*1024*1024) throws -> Data {
        let fd = open(url.path,O_RDONLY|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK)
        guard fd >= 0 else { throw ExamError.invalid("不能读取新版精讲文件，未覆盖。") }
        let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd,&info) == 0, (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              info.st_size > 0, info.st_size <= limit else { throw ExamError.invalid("新版精讲文件长度异常。") }
        let data = try handle.readToEnd() ?? Data()
        guard data.count == info.st_size else { throw ExamError.invalid("新版精讲文件读取不完整。") }
        return data
    }
    private func encode(_ r: ProfessionalRecallRecord,sprint: RefinedSprintState? = nil) throws -> Data {
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        let format = sprintArchive != nil ? Self.pocketFiveFormat : sprint != nil ? Self.sprintFormat : Self.format
        return try enc.encode(Disk(format:format,subject:subject,courseSHA256:courseSHA,record:r,sprint:sprint,sprintArchive:sprintArchive))
    }
    private func replaceCurrent(with bytes:Data,previous:Data) throws {
        do {
            try writer(bytes,currentURL)
            guard try Self.read(currentURL) == bytes else { throw ExamError.invalid("精讲记录写后核验失败。") }
        } catch {
            // A synchronized write may fail after rename. Only roll back our exact candidate.
            if let observed = try? Self.read(currentURL), observed == bytes {
                try DurableFile.write(previous,to:currentURL)
                guard try Self.read(currentURL) == previous else { throw ExamError.invalid("精讲记录恢复核验失败。") }
            }
            throw error
        }
    }
    private func currentBytes() -> Data? {
        do {
            let old = try Self.read(currentURL)
            guard StudySHA256.hex(old) == committedSHA else { throw ExamError.invalid("精讲记录已被另一页面更新，请重新打开；未覆盖记录。") }
            return old
        } catch {
            blocked = true; self.error=error.localizedDescription; return nil
        }
    }
    private func persist(_ bytes:Data,previous:Data) -> Bool {
        do { try replaceCurrent(with:bytes,previous:previous) }
        catch { blocked=true; self.error=error.localizedDescription; return false }
        committedSHA=StudySHA256.hex(bytes)
        self.error=nil
        return true
    }
    @discardableResult private func changeSprint(_ action:(inout RefinedSprintState)throws->Void) -> Bool {
        guard !blocked, let original=sprint, let live=engine, let old=currentBytes() else { return false }
        do {
            var next=original
            try action(&next)
            guard next != original else { self.error=nil; return false }
            guard persist(try encode(live.record,sprint:next),previous:old) else { return false }
            sprint=next
            return true
        } catch { self.error=error.localizedDescription; return false }
    }
    @discardableResult private func change(_ action:(ProfessionalRecallEngine)throws->Void) -> Bool {
        guard !blocked, sprint == nil, let live=engine, let old=currentBytes() else { return false }
        do {
            let next = try live.fork()
            try action(next)
            guard next.record != live.record else { self.error=nil; return false }
            guard persist(try encode(next.record),previous:old) else { return false }
            engine=next
            return true
        } catch {
            self.error=error.localizedDescription; return false
        }
    }
    func start(now: Date = Date()) {
        if sprint != nil { changeSprint { try $0.start(ids:orderedIDs,now:now) }; return }
        change { try $0.start(day:UInt32(ConceptCalendar.studyDay(now)),now:now,teachingSlots:teachingSlots) }
    }
    func startSupplement(now: Date = Date()) {
        changeSprint { try $0.start(ids:orderedIDs,now:now,supplemental:true) }
    }
    func reveal(token: UUID, now: Date = Date()) {
        if sprint != nil { changeSprint { try $0.reveal(token:token,now:now) }; return }
        change { try $0.reveal(token:token,now:now) }
    }
    func grade(remembered: Bool, token: UUID, now: Date = Date()) {
        if sprint != nil {
            if changeSprint({ try $0.grade(remembered:remembered,token:token,now:now) }),
               let attempt=sprint?.attempts.last, !attempt.supplemental {
                HourlyStudyAnswer(area:subject.rawValue,itemID:attempt.cardID,at:attempt.at,firstPass:attempt.firstPass).post()
            }
            return
        }
        guard let e=engine, let p=presentation, p.id == token else { return }
        let first = sprintArchive?.cards[p.cardID] == nil && !e.record.attempts.contains(where:{$0.cardID == p.cardID}) && !familiarRefs.contains(current?.id ?? "")
        let count=e.record.attempts.count
        if change({ try $0.grade(remembered:remembered,token:token,now:now,fiveRepeats:fiveRepeats) }),
           let attempt=engine?.record.attempts.last, engine?.record.attempts.count==count+1, attempt.presentationID==token {
            HourlyStudyAnswer(area:subject.rawValue,itemID:attempt.cardID,at:attempt.at,firstPass:first).post()
        }
    }
    func markFamiliar(token: UUID, now: Date = Date()) {
        if sprint != nil { changeSprint { try $0.markFamiliar(token:token,now:now) }; return }
        change { try $0.markFamiliar(token:token,now:now) }
    }
    func postpone(token: UUID, now: Date = Date()) {
        if sprint != nil { changeSprint { try $0.postpone(token:token,now:now) }; return }
        change { candidate in
            guard candidate.record.presentation?.id == token else { return }
            guard try candidate.postpone(token:token,now:now) else { throw ExamError.invalid("本轮没有其他小问可换，当前题仍保留。") }
        }
    }
    func requeue(ref: String, now: Date = Date()) {
        let id=namespace+ref
        guard index[id] != nil else { error="当前课程不存在这个小问。"; return }
        if sprint != nil { changeSprint { try $0.requeue(id:id,now:now) }; return }
        change { _ = try $0.requeue(cardID:id,now:now) }
    }
}

/// Only used by the two refined recall courses. The Pocket record is retained as
/// migration evidence. The first normal grade on a day drives the due date;
/// the all-ratings model also receives any optional same-day practice.
struct RefinedSprintState: Codable, Equatable {
    struct Miss: Codable, Equatable {
        let at: Date
        let day: UInt32
    }
    struct Card: Codable, Equatable {
        var due: UInt32?
        var daily: FSRS6Shadow.Memory?
        var all: FSRS6Shadow.Memory?
        var lastMiss: Miss?
        var lastSupplementDay: UInt32?
        var familiar = false
    }
    struct Attempt: Codable, Equatable {
        let token: UUID
        let cardID: String
        let at: Date
        let day: UInt32
        let remembered, firstPass, supplemental: Bool
    }

    private(set) var cards: [String: Card] = [:]
    private(set) var attempts: [Attempt] = []
    private(set) var queue: [String] = []
    private(set) var presentation: ProfessionalRecallPresentation?
    private(set) var supplemental = false
    private var lastAt: Date?
    private var lastDay: UInt32
    private static let limit = 25

    @MainActor init(legacy: ProfessionalRecallEngine, ids: [String], now: Date) throws {
        let info = try legacy.info
        lastDay = max(info.day, info.selection_day)
        let today = try day(on:now)
        for (id,packed) in try legacy.packedCardsByID() where packed != 0 {
            let level = (packed >> 16) & 15
            let familiar = packed & (1 << 21) != 0
            let due = !familiar && (1...10).contains(level) ? packed & 65_535 : nil
            if familiar || packed & (1 << 20) != 0 || due != nil {
                cards[id] = .init(due:due,familiar:familiar)
            }
        }
        for attempt in legacy.record.attempts {
            var card = cards[attempt.cardID] ?? Card()
            let rating = attempt.remembered ? 3 : 1
            // Legacy assessments use their stored calendar days. Clustered
            // term repetitions must not be treated as independent daily grades.
            if card.daily?.lastDay != attempt.day {
                card.daily = try FSRS6Shadow.review(card.daily,day:attempt.day,rating:rating).memory
            }
            card.all = try FSRS6Shadow.review(card.all,day:attempt.day,rating:rating).memory
            card.lastMiss = attempt.remembered ? nil : .init(at:attempt.at,day:attempt.day)
            cards[attempt.cardID] = card
        }
        // Keep an unfinished first view, including a revealed answer. Old
        // mandatory repetitions already have a due date in the saved slot.
        if let head = legacy.record.presentation, ids.contains(head.cardID),
           let old = try legacy.transferState(for:head.cardID,sourceScope:"sprint-migration"), old.failedRound == 0 {
            presentation = head
            queue = [head.cardID] + Array(selection(ids:ids.filter { $0 != head.cardID },day:today).prefix(Self.limit-1))
        }
    }

    func validate(ids: Set<String>) throws {
        let tokens = Set(attempts.map(\.token))
        guard Set(cards.keys).isSubset(of:ids), Set(queue).isSubset(of:ids), Set(queue).count == queue.count,
              queue.count <= Self.limit, queue.first == presentation?.cardID, !queue.isEmpty || !supplemental,
              queue.allSatisfy({ cards[$0]?.familiar != true }), tokens.count == attempts.count,
              presentation.map({ !tokens.contains($0.id) }) ?? true,
              attempts.allSatisfy({ cards[$0.cardID] != nil && $0.at.timeIntervalSince1970.isFinite &&
                  $0.day <= lastDay && (!$0.supplemental || !$0.firstPass) }),
              lastAt?.timeIntervalSince1970.isFinite ?? true else {
            throw ExamError.invalid("冲刺双 FSRS 的小问编号、断点或自评记录不一致，原记录已保留。")
        }
    }

    @MainActor func pocketProjection(legacy: ProfessionalRecallEngine, asOf now: Date) throws
        -> (values: [String: UInt32], resume: ProfessionalRecallPresentation?) {
        _ = try day(on:now)
        let before=try legacy.packedCardsByID()
        let learned: UInt32 = 1 << 20, familiar: UInt32 = 1 << 21
        let intervals: [UInt32] = [1,2,3,5,7,10,15,30,90,180]
        let values = Dictionary(uniqueKeysWithValues:legacy.activeCardIDs.map { id -> (String,UInt32) in
            let old=before[id] ?? 0
            guard let card=cards[id] else { return (id,old) }
            if card.familiar { return (id,(old & ~(1 << 22)) | familiar) }
            guard let due=card.due else { return (id,learned | 65_535) }
            let oldLevel=(old >> 16) & 15
            let gap=card.daily.map { due > $0.lastDay ? due-$0.lastDay : 1 } ?? 1
            let level: UInt32
            if (1...10).contains(oldLevel), old & 65_535 == due { level=oldLevel }
            else { level=UInt32((intervals.firstIndex { $0 >= gap } ?? 9)+1) }
            // Keep the recorded due day. An FSRS memory estimate cannot be
            // translated exactly into a Pocket level, so use its current interval.
            return (id,learned | (level << 16) | due)
        })
        let resume = presentation.flatMap { shown -> ProfessionalRecallPresentation? in
            guard !supplemental, let packed=values[shown.cardID], packed & familiar == 0,
                  packed & learned == 0 || ((packed >> 16) & 15) > 0 else { return nil }
            return shown
        }
        return (values,resume)
    }

    mutating func restrictQueue(to active: Set<String>) {
        queue.removeAll { !active.contains($0) }
        if queue.first != presentation?.cardID { presentNext() }
    }

    private func day(on now: Date) throws -> UInt32 {
        guard now.timeIntervalSince1970.isFinite, lastAt.map({ now >= $0 }) ?? true,
              let today = try? ConceptCalendar.studyDay(now), (18_000...50_000).contains(today),
              UInt32(today) >= lastDay else { throw ExamError.invalid("手机日期早于上一条背卡记录，原记录已保留。") }
        return UInt32(today)
    }

    private mutating func rememberTime(_ now: Date, day: UInt32) {
        lastAt=now; lastDay=day
    }

    private func selection(ids: [String], day: UInt32) -> [String] {
        let due = ids.filter { id in
            guard let card=cards[id], !card.familiar, let date=card.due else { return false }
            return date <= day
        }
        return Array((due + ids.filter { cards[$0] == nil }).prefix(Self.limit))
    }

    func supplementCandidates(ids: [String], now: Date) -> [String] {
        guard let today=try? day(on:now) else { return [] }
        return ids.filter { id in
            guard let card=cards[id], !card.familiar, let miss=card.lastMiss,
                  miss.day == today, card.lastSupplementDay != today else { return false }
            return now.timeIntervalSince(miss.at) >= 600
        }
    }

    mutating func start(ids: [String], now: Date, supplemental: Bool = false) throws {
        let today=try day(on:now)
        guard queue.isEmpty else { return }
        let next = supplemental ? Array(supplementCandidates(ids:ids,now:now).prefix(Self.limit)) : selection(ids:ids,day:today)
        guard !next.isEmpty else { return }
        queue=next; self.supplemental=supplemental
        presentNext()
        rememberTime(now,day:today)
    }

    mutating func reveal(token: UUID, now: Date) throws {
        guard presentation?.id == token, presentation?.revealed == false else { return }
        let today=try day(on:now)
        presentation?.revealed=true
        rememberTime(now,day:today)
    }

    mutating func grade(remembered: Bool, token: UUID, now: Date) throws {
        guard let shown=presentation, shown.id == token else { return }
        guard shown.revealed else { throw ExamError.invalid("请先回忆并翻开答案，再自评。") }
        let today=try day(on:now), id=shown.cardID
        let firstPass=cards[id] == nil
        var card=cards[id] ?? Card()
        let rating=remembered ? 3 : 1
        let milliseconds=Int64(now.timeIntervalSince1970*1_000)
        if supplemental {
            card.lastSupplementDay=today
        } else {
            if card.daily?.lastDay != today {
                card.daily=try FSRS6Shadow.review(card.daily,day:today,rating:rating,timestampMs:milliseconds).memory
            }
            card.due = remembered ? (firstPass ? nil : max(today+1,card.daily?.dueDay ?? today+1)) : today+1
            card.lastMiss = remembered ? nil : .init(at:now,day:today)
        }
        card.all=try FSRS6Shadow.review(card.all,day:today,rating:rating,timestampMs:milliseconds).memory
        cards[id]=card
        attempts.append(.init(token:token,cardID:id,at:now,day:today,remembered:remembered,firstPass:firstPass,supplemental:supplemental))
        queue.removeFirst()
        presentNext()
        rememberTime(now,day:today)
    }

    mutating func markFamiliar(token: UUID, now: Date) throws {
        guard let shown=presentation, shown.id == token else { return }
        let today=try day(on:now)
        cards[shown.cardID,default:Card()].familiar=true
        queue.removeFirst()
        presentNext()
        rememberTime(now,day:today)
    }

    mutating func postpone(token: UUID, now: Date) throws {
        guard presentation?.id == token else { return }
        guard queue.count > 1 else { throw ExamError.invalid("本轮没有其他小问可换，当前题仍保留。") }
        let today=try day(on:now)
        queue.append(queue.removeFirst())
        presentNext()
        rememberTime(now,day:today)
    }

    mutating func requeue(id: String, now: Date) throws {
        guard var card=cards[id], !queue.contains(id) else { return }
        let today=try day(on:now)
        card.familiar=false; card.due=today; card.lastMiss=nil
        cards[id]=card
        rememberTime(now,day:today)
    }

    private mutating func presentNext() {
        presentation=queue.first.map { .init(id:UUID(),cardID:$0,revealed:false) }
        if queue.isEmpty { supplemental=false }
    }
}
