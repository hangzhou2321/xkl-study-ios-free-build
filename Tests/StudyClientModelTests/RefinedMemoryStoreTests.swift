#if canImport(Combine)
import Foundation
import XCTest
import StudyCore
@testable import StudyClientModel

final class RefinedMemoryStoreTests: XCTestCase {
    private let now=Date(timeIntervalSince1970:1_799_500_000)
    // Existing migration fixtures intentionally write the previous release's format.
    @MainActor private func legacyStore(subject: ConceptSubject, baseDirectory: URL, courseData: Data,
        supplementData: Data? = nil, previousSupplementData: Data? = nil, earlierSupplementData: Data? = nil,
        wordingData: Data? = nil, referenceScopeData: Data? = nil, teachingLayoutData: Data? = nil, now: Date,
        writer: @escaping (Data,URL) throws -> Void = DurableFile.write) -> RefinedMemoryStore {
        RefinedMemoryStore(subject:subject,baseDirectory:baseDirectory,courseData:courseData,
            supplementData:supplementData,previousSupplementData:previousSupplementData,
            earlierSupplementData:earlierSupplementData,wordingData:wordingData,referenceScopeData:referenceScopeData,
            teachingLayoutData:teachingLayoutData,now:now,useSprint:false,fiveRepeats:false,writer:writer)
    }

    @MainActor func testBothCoursesGraduateFirstCorrectAndKeepOptionalPracticeOutOfDailySchedule() throws {
        for (subject,name) in [(ConceptSubject.power,"电力系统"),(.computer,"计算机")] {
            let root=try workspace(), raw=try data(name)
            func open() -> RefinedMemoryStore {
                RefinedMemoryStore(subject:subject,baseDirectory:root,courseData:raw,now:now,useSprint:true)
            }
            var store=open(); ready(store)
            let later=now.addingTimeInterval(600), tomorrow=now.addingTimeInterval(86_400)
            func rate(_ remembered: Bool, at date: Date) throws -> String {
                let shown=try XCTUnwrap(store.presentation)
                store.reveal(token:shown.id,now:date)
                store.grade(remembered:remembered,token:shown.id,now:date)
                ready(store)
                return shown.cardID
            }
            store.start(now:now)
            let miss=try rate(false,at:now)
            let pass=try rate(true,at:now)
            XCTAssertNotEqual(miss,pass)
            let familiar=try XCTUnwrap(store.current?.id)
            store.markFamiliar(token:try XCTUnwrap(store.presentation?.id),now:now)
            XCTAssertNil(store.presentation)
            XCTAssertEqual(store.stats(on:now)?.due,0)
            XCTAssertEqual(store.firstPassRemaining,0)
            XCTAssertEqual(store.firstGradedCount(on:now,calendar:.current),2)
            XCTAssertEqual(store.familiarRefs,[familiar])
            store.start(now:now)
            XCTAssertNil(store.presentation)
            XCTAssertEqual(store.supplementCount(on:later.addingTimeInterval(-1)),0)
            XCTAssertEqual(store.supplementCount(on:later),1)
            store.startSupplement(now:later)
            let cutoff=try XCTUnwrap(store.sprint?.cards[miss]?.daily)
            XCTAssertTrue(store.isSupplementalRound)
            let frozen=store.presentation
            store=open(); ready(store)
            XCTAssertEqual(store.presentation,frozen)
            XCTAssertTrue(store.isSupplementalRound)
            XCTAssertEqual(try rate(false,at:later),miss)
            XCTAssertEqual(store.sprint?.cards[miss]?.daily,cutoff)
            XCTAssertNotEqual(store.sprint?.cards[miss]?.all,cutoff)
            XCTAssertEqual(store.supplementCount(on:later.addingTimeInterval(600)),0)
            XCTAssertEqual(store.firstGradedCount(on:now,calendar:.current),2)
            XCTAssertEqual(store.stats(on:tomorrow)?.due,1)
            store.start(now:tomorrow)
            XCTAssertEqual(try rate(true,at:tomorrow),miss)
            XCTAssertNil(store.presentation)
            XCTAssertNil(store.sprint?.cards[pass]?.due)
            XCTAssertGreaterThan(try XCTUnwrap(store.sprint?.cards[miss]?.due),cutoff.lastDay+1)
        }
    }

    @MainActor func testUpgradeKeepsOriginalHistoryAndRealHeadAndRemovesPocketRepetitions() throws {
        let root=try workspace(), raw=try data("电力系统")
        let old=legacyStore(subject:.power,baseDirectory:root,courseData:raw,now:now)
        old.start(now:now)
        let known=try XCTUnwrap(old.presentation)
        old.reveal(token:known.id,now:now)
        old.grade(remembered:true,token:known.id,now:now)
        let miss=try XCTUnwrap(old.presentation)
        old.reveal(token:miss.id,now:now)
        old.grade(remembered:false,token:miss.id,now:now)
        let pending=try XCTUnwrap(old.presentation)
        XCTAssertNotEqual(pending.cardID,miss.cardID)
        old.reveal(token:pending.id,now:now)
        let archived=try XCTUnwrap(old.engine?.record), saved=try Data(contentsOf:pointer(root,"power"))
        let store=RefinedMemoryStore(subject:.power,baseDirectory:root,courseData:raw,now:now,useSprint:true)
        ready(store)
        XCTAssertEqual(store.presentation,old.presentation)
        XCTAssertTrue(store.presentation?.revealed == true)
        XCTAssertEqual(store.engine?.record,archived)
        XCTAssertEqual(try Data(contentsOf:pointer(root,"power")),saved)
        store.grade(remembered:true,token:pending.id,now:now)
        XCTAssertNil(store.presentation)
        XCTAssertEqual(store.engine?.record,archived)
        XCTAssertEqual(store.sprint?.attempts.count,1)
        XCTAssertEqual(store.sprint?.cards[miss.cardID]?.due,UInt32(try ConceptCalendar.studyDay(now))+1)
        XCTAssertEqual(store.firstPassRemaining,0)
        let reopened=RefinedMemoryStore(subject:.power,baseDirectory:root,courseData:raw,now:now,useSprint:true)
        ready(reopened)
        XCTAssertEqual(reopened.engine?.record,archived)
        XCTAssertEqual(reopened.sprint,store.sprint)
        reopened.start(now:now)
        XCTAssertNil(reopened.presentation)
    }

    @MainActor func testSprintWriteFailureDoesNotCountAGradeOrEraseTheLegacyRecord() throws {
        let root=try workspace(),raw=try data("计算机")
        let initial=RefinedMemoryStore(subject:.computer,baseDirectory:root,courseData:raw,now:now,useSprint:true)
        initial.start(now:now)
        let token=try XCTUnwrap(initial.presentation?.id)
        initial.reveal(token:token,now:now)
        let url=pointer(root,"computer"),before=try Data(contentsOf:url)
        let failing=RefinedMemoryStore(subject:.computer,baseDirectory:root,courseData:raw,now:now,useSprint:true) { data,url in
            try DurableFile.write(data,to:url)
            throw NSError(domain:"SprintAfterRename",code:1)
        }
        failing.grade(remembered:false,token:token,now:now)
        XCTAssertTrue(failing.blocked)
        XCTAssertEqual(try Data(contentsOf:url),before)
        let reopened=RefinedMemoryStore(subject:.computer,baseDirectory:root,courseData:raw,now:now,useSprint:true)
        ready(reopened)
        XCTAssertEqual(reopened.presentation,initial.presentation)
        XCTAssertEqual(reopened.sprint?.attempts.count,0)
        XCTAssertEqual(reopened.engine?.record,initial.engine?.record)
    }

    @MainActor func testSprintCapsARoundAt25DistinctQuestions() throws {
        let root=try workspace()
        var raw=try XCTUnwrap(JSONSerialization.jsonObject(with:data("计算机")) as? [String:Any])
        var groups=try XCTUnwrap(raw["cards"] as? [[String:Any]])
        let rows=try XCTUnwrap(groups[0]["rows"] as? [[String:Any]])
        groups[0]["rows"]=(1...26).map { number in
            rows[1].merging(["ref":"unit#\(number)"]) { _, ref in ref }
        }
        raw["cards"]=groups
        let course=try JSONSerialization.data(withJSONObject:raw,options:.sortedKeys)
        let store=RefinedMemoryStore(subject:.computer,baseDirectory:root,courseData:course,now:now,useSprint:true)
        ready(store)
        store.start(now:now)
        XCTAssertEqual(store.sprint?.queue.count,25)
        for _ in 0..<25 {
            let token=try XCTUnwrap(store.presentation?.id)
            store.reveal(token:token,now:now)
            store.grade(remembered:false,token:token,now:now)
        }
        XCTAssertNil(store.presentation)
        XCTAssertEqual(Set(store.sprint?.attempts.map(\.cardID) ?? []).count,25)
        XCTAssertEqual(store.firstPassRemaining,1)
        store.start(now:now)
        XCTAssertEqual(store.current?.id,"unit#26")
    }

    @MainActor func testReturnToEnglishPreservesSprintProgressAndUsesFiveRepetitions() throws {
        for (subject,name) in [(ConceptSubject.power,"电力系统"),(.computer,"计算机")] {
            let root=try workspace(), raw=try data(name)
            let old=RefinedMemoryStore(subject:subject,baseDirectory:root,courseData:raw,now:now,useSprint:true)
            old.start(now:now)
            let pass=try XCTUnwrap(old.presentation)
            old.reveal(token:pass.id,now:now); old.grade(remembered:true,token:pass.id,now:now)
            let miss=try XCTUnwrap(old.presentation)
            old.reveal(token:miss.id,now:now); old.grade(remembered:false,token:miss.id,now:now)
            let pending=try XCTUnwrap(old.presentation)
            old.reveal(token:pending.id,now:now)
            let url=pointer(root,subject.rawValue), before=try Data(contentsOf:url)
            let store=RefinedMemoryStore(subject:subject,baseDirectory:root,courseData:raw,now:now)
            ready(store)
            XCTAssertFalse(store.usesSprint)
            XCTAssertEqual(store.presentation,old.presentation)
            XCTAssertEqual(store.stats(on:now)?.recalled,1)
            XCTAssertEqual(store.stats(on:now)?.forgotten,1)
            XCTAssertEqual(store.stats(on:now)?.due,0)
            XCTAssertEqual(store.stats(on:now.addingTimeInterval(86_400))?.due,1)
            let backup=url.deletingLastPathComponent().appendingPathComponent("before-pocket-five-"+StudySHA256.hex(before)+".json")
            XCTAssertEqual(try Data(contentsOf:backup),before)
            store.grade(remembered:false,token:pending.id,now:now)
            ready(store)
            let saved=try XCTUnwrap(store.engine?.transferState(for:pending.cardID,sourceScope:"test"))
            XCTAssertEqual(saved.stageMask,0b00111110)
            let reopened=RefinedMemoryStore(subject:subject,baseDirectory:root,courseData:raw,now:now)
            ready(reopened)
            XCTAssertEqual(reopened.stats(on:now)?.forgotten,2)
            XCTAssertEqual(reopened.engine?.record,store.engine?.record)
        }
    }

    @MainActor func testAppendedTeachingGroupKeepsExistingQuestionPositionsAndProgress() throws {
        let root=try workspace(), raw=try data("电力系统")
        let previous=RefinedMemoryStore(subject:.power,baseDirectory:root,courseData:raw,now:now)
        previous.start(now:now)
        let token=try XCTUnwrap(previous.presentation?.id)
        previous.reveal(token:token,now:now)
        previous.grade(remembered:true,token:token,now:now)
        let old=try XCTUnwrap(previous.engine?.record)
        let extra=try JSONSerialization.data(withJSONObject:[
            "subject":"power","baseSHA256":StudySHA256.hex(raw),
            "groups":[["key":"safety","title":"安全用电","chapter":"安全用电",
                       "evidence":["label":"补充","detail":"合成讲义"]]],
            "additions":[["group":"safety","row":["ref":"safety#voltage","q":"见哪两个位置？",
                "a":"两脚","kind":"判断","how":"B","note":"","colors":[]],"source":"合成讲义"]]
        ],options:.sortedKeys)
        let layout=try JSONSerialization.data(withJSONObject:["subject":"power","courseSHA256":StudySHA256.hex(extra),
                                                               "groups":["unit","safety"]])
        let current=RefinedMemoryStore(subject:.power,baseDirectory:root,courseData:raw,supplementData:extra,
                                       teachingLayoutData:layout,now:now)
        ready(current)
        XCTAssertEqual(current.entries.map(\.id),previous.entries.map(\.id)+["safety#voltage"])
        XCTAssertEqual(current.entries.last?.position,4)
        XCTAssertEqual(current.entries.last?.group.title,"安全用电")
        XCTAssertEqual(current.engine?.record.attempts,old.attempts)
        XCTAssertEqual(current.presentation,previous.presentation)
        XCTAssertEqual(current.firstPassRemaining,previous.firstPassRemaining+1)
    }
    private func data(_ name:String, variant:String="") throws -> Data {
        let rows:[[String:Any]]=[
            ["ref":"unit#1","q":"先看哪个条件"+variant,"a":"先看边界","how":"A","kind":"直接认","note":"","colors":[["field":"a","color":"red","text":"边界","location":2]]],
            ["ref":"unit#3","q":"下一个条件","a":"再看方向","how":"B","kind":"判断","note":"","colors":[],"core":["方向"]],
            ["ref":"unit#extra-a","q":"第三个条件","a":"检查是否满足","how":"C","kind":"换问","note":"","colors":[]]
        ]
        let raw:[String:Any]=["subject":name,"baseSHA256":String(repeating:"a",count:64),
                               "cards":[["key":"unit","title":"合成单元","chapter":"练习章",
                                         "evidence":["label":"示例","detail":"仅测试使用"],"rows":rows]]]
        return try JSONSerialization.data(withJSONObject:raw,options:.sortedKeys)
    }
    private func workspace() throws -> URL {
        let f=FileManager.default.temporaryDirectory.appendingPathComponent("refined-memory-test-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:f,withIntermediateDirectories:true)
        addTeardownBlock { try? FileManager.default.removeItem(at:f) }
        return f
    }
    private func supplement(for base:Data, ref:String="unit#brief", group:String="unit") throws -> Data {
        let row:[String:Any]=["ref":ref,"q":"换个条件时看哪里","a":"先检查位置","kind":"判断","how":"B","note":"","colors":[]]
        let extra:[String:Any]=["subject":"power","baseSHA256":StudySHA256.hex(base),
                               "additions":[["group":group,"row":row,"source":"合成讲义第1页"]]]
        return try JSONSerialization.data(withJSONObject:extra,options:.sortedKeys)
    }
    private func twoGroups() throws -> Data {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with:data("电力系统")) as? [String:Any])
        var groups = try XCTUnwrap(json["cards"] as? [[String:Any]])
        let row:[String:Any] = ["ref":"other#1","q":"另组的条件","a":"角度","kind":"判断","how":"A","note":"","colors":[]]
        groups.append(["key":"other","title":"第二组","chapter":"下一章","evidence":["label":"示例","detail":"合成内容"],"rows":[row]])
        json["cards"]=groups
        return try JSONSerialization.data(withJSONObject:json,options:.sortedKeys)
    }
    @MainActor func testDirectoryAndActualFirstLearningStayInTeachingOrderAfterMigrationAndReopen() async throws {
        let raw=try twoGroups(),extra=try supplement(for:raw)
        let expected=["unit#1","unit#3","unit#extra-a","unit#brief","other#1"]
        for hasPreviousCourse in [false,true] {
            let root=try workspace()
            if hasPreviousCourse {
                let old=legacyStore(subject:.power,baseDirectory:root,courseData:raw,now:now);ready(old)
            }
            var current=legacyStore(subject:.power,baseDirectory:root,courseData:raw,supplementData:extra,now:now)
            ready(current);XCTAssertEqual(current.entries.map(\.id),expected)
            let slots=hasPreviousCourse ? ["unit#1","unit#3","unit#extra-a","other#1","unit#brief"] : expected
            XCTAssertEqual(current.engine?.record.cardIDs,slots.map { "refined-power:"+$0 })
            current.start(now:now);ready(current)
            for (index,ref) in expected.enumerated() {
                XCTAssertEqual(current.current?.id,ref)
                let token=try XCTUnwrap(current.presentation).id
                if index==3 {
                    current.reveal(token:token,now:now)
                    current=legacyStore(subject:.power,baseDirectory:root,courseData:raw,supplementData:extra,now:now)
                    ready(current);XCTAssertEqual(current.presentation?.id,token);XCTAssertTrue(current.presentation?.revealed == true)
                }
                current.markFamiliar(token:token,now:now);ready(current)
                XCTAssertEqual(current.familiarRefs,Set(expected.prefix(index+1)))
                XCTAssertEqual(current.firstPassRemaining,expected.count-index-1)
            }
        }
    }
    @MainActor func testTeachingLayoutReordersFirstLearningWithoutChangingSavedSlots() throws {
        let raw=try twoGroups()
        let layout=try JSONSerialization.data(withJSONObject:[
            "subject":"power","courseSHA256":StudySHA256.hex(raw),
            "groups":["other","unit"],"chapterTitles":["other":"练习章"]
        ])
        let root=try workspace()
        let old=legacyStore(subject:.power,baseDirectory:root,courseData:raw,now:now)
        ready(old)
        let oldRecord=try XCTUnwrap(old.engine?.record)
        let current=legacyStore(subject:.power,baseDirectory:root,courseData:raw,
                                       teachingLayoutData:layout,now:now)
        ready(current)
        XCTAssertEqual(current.entries.map(\.id),["other#1","unit#1","unit#3","unit#extra-a"])
        XCTAssertEqual(current.entries.first?.group.chapter,"练习章")
        XCTAssertEqual(current.course?.cards.map(\.key),["other","unit"])
        XCTAssertEqual(current.engine?.record.cardIDs,oldRecord.cardIDs)
        XCTAssertEqual(current.engine?.record.attempts,oldRecord.attempts)
        current.start(now:now); ready(current)
        XCTAssertEqual(current.current?.id,"other#1")
    }
    @MainActor func testReferenceScopeParksAnActiveAndAnAlreadyScoredQuestion() async throws {
        let raw=try twoGroups(), extra=try supplement(for:raw)
        let root=try workspace()
        let legacy=legacyStore(subject:.power,baseDirectory:root,courseData:raw,now:now)
        legacy.start(now:now); ready(legacy)
        let scored=try XCTUnwrap(legacy.presentation)
        legacy.reveal(token:scored.id,now:now)
        legacy.grade(remembered:true,token:scored.id,now:now)
        let pending=try XCTUnwrap(legacy.presentation)
        legacy.reveal(token:pending.id,now:now)
        let attempts=legacy.engine?.record.attempts
        let scope=try JSONSerialization.data(withJSONObject:[
            "subject":"power","courseSHA256":StudySHA256.hex(extra),"refs":["unit#1","unit#3"]
        ],options:.sortedKeys)
        func updated() -> RefinedMemoryStore {
            legacyStore(subject:.power,baseDirectory:root,courseData:raw,supplementData:extra,
                               referenceScopeData:scope,now:now)
        }
        let model=updated(); ready(model)
        XCTAssertEqual(model.entries.map(\.id),["unit#extra-a","unit#brief","other#1"])
        XCTAssertEqual(model.engine?.record.attempts,attempts)
        XCTAssertEqual(model.engine?.record.parkedCards?[pending.cardID]?.presentation,legacy.presentation)
        XCTAssertEqual(model.engine?.record.activeCardIDs?.count,3)
        let reopened=updated(); ready(reopened)
        reopened.start(now:now); ready(reopened)
        for _ in 0..<5 {
            guard let prompt=reopened.presentation else { break }
            XCTAssertFalse([scored.cardID,pending.cardID].contains(prompt.cardID))
            reopened.markFamiliar(token:prompt.id,now:now); ready(reopened)
        }
        reopened.start(now:now); ready(reopened)
        XCTAssertEqual(reopened.engine?.record.attempts,attempts)
    }

    @MainActor func testMatchedRevisionKeepsTheOriginalIdentityAndRelocatesOriginalBookMark() async throws {
        let raw=try data("电力系统"), root=try workspace()
        let original=legacyStore(subject:.power,baseDirectory:root,courseData:raw,now:now);ready(original)
        original.start(now:now);let shown=try XCTUnwrap(original.presentation)
        original.reveal(token:shown.id,now:now)
        let row=try XCTUnwrap(original.current).row
        let currentURL=pointer(root,"power"), before=try Data(contentsOf:currentURL)
        func overlay(old:String,answer:String) throws -> Data {
            let revision=["ref":row.ref,"oldQ":row.q,"oldA":old,"q":row.q,"a":answer,"source":"合成课本第2页"]
            let document:[String:Any]=["subject":"power","baseSHA256":StudySHA256.hex(raw),"additions":[],"revisions":[revision]]
            return try JSONSerialization.data(withJSONObject:document,options:.sortedKeys)
        }
        for bad in [try overlay(old:"错版",answer:"先检查边界"),try overlay(old:row.a,answer:"改看其他"),
                    try overlay(old:row.a,answer:"原边界和新边界")] {
            let skipped=legacyStore(subject:.power,baseDirectory:root,courseData:raw,supplementData:bad,now:now)
            XCTAssertTrue(skipped.blocked);XCTAssertEqual(try Data(contentsOf:currentURL),before)
        }
        let valid=try overlay(old:row.a,answer:"先检查边界")
        let revised=legacyStore(subject:.power,baseDirectory:root,courseData:raw,supplementData:valid,now:now)
        ready(revised);XCTAssertEqual(revised.presentation,original.presentation)
        XCTAssertEqual(revised.current?.row.a,"先检查边界");XCTAssertEqual(revised.current?.row.colors.first?.location,3)
        XCTAssertEqual(revised.current?.group.evidence.detail,"合成课本第2页")
        XCTAssertEqual(revised.engine?.record,original.engine?.record)
        XCTAssertEqual(revised.engine?.deck.cards.first?.card.answer,row.a)
        revised.grade(remembered:false,token:shown.id,now:now);ready(revised)
        XCTAssertEqual(revised.engine?.record.attempts.count,1)
    }
    @MainActor private func ready(_ s:RefinedMemoryStore,file:StaticString=#filePath,line:UInt=#line) {
        XCTAssertFalse(s.blocked,s.error ?? "",file:file,line:line);XCTAssertNil(s.error,file:file,line:line)
        XCTAssertNotNil(s.engine,file:file,line:line)
    }
    private func pointer(_ root:URL,_ subject:String)->URL {
        root.appendingPathComponent("RefinedMemory/"+subject+"/current.json")
    }
    @MainActor func testSeparateRowsResumeBeforeGradeAndOneActualAttempt() async throws {
        let root=try workspace(), raw=try data("计算机"), powerRaw=try data("电力系统")
        let power=legacyStore(subject:.power,baseDirectory:root,courseData:powerRaw,now:now);ready(power)
        let powerBytes=try Data(contentsOf:pointer(root,"power")), old=root.appendingPathComponent("HandbookWordRecall/computer/current.json")
        try FileManager.default.createDirectory(at:old.deletingLastPathComponent(),withIntermediateDirectories:true)
        let sentinel=Data("untouched legacy-state".utf8);try sentinel.write(to:old)
        let s=legacyStore(subject:.computer,baseDirectory:root,courseData:raw,now:now);ready(s)
        XCTAssertEqual(s.entries.map(\.id),["unit#1","unit#3","unit#extra-a"])
        XCTAssertEqual(s.stats(on:now)?.total,3);XCTAssertEqual(s.firstPassRemaining,3)
        XCTAssertEqual(s.engine?.record.migration.sourceRecords,[])
        s.start(now:now);ready(s)
        let shown=try XCTUnwrap(s.presentation), item=try XCTUnwrap(s.current)
        XCTAssertEqual(shown.cardID,"refined-computer:"+item.id)
        s.grade(remembered:true,token:shown.id,now:now);XCTAssertNotNil(s.error)
        XCTAssertEqual(s.engine?.record.attempts.count,0)
        s.reveal(token:shown.id,now:now);ready(s);XCTAssertEqual(s.presentation?.revealed,true)
        let currentFile=pointer(root,"computer"), checkpoint=try Data(contentsOf:currentFile)
        let resumed=legacyStore(subject:.computer,baseDirectory:root,courseData:raw,now:now);ready(resumed)
        XCTAssertEqual(try Data(contentsOf:currentFile),checkpoint)
        XCTAssertEqual(resumed.presentation?.id,shown.id);XCTAssertEqual(resumed.current?.row.ref,item.row.ref)
        let tomorrow=now.addingTimeInterval(86_400)
        resumed.start(now:tomorrow); ready(resumed);XCTAssertEqual(resumed.presentation?.id,shown.id)
        XCTAssertEqual(resumed.presentation?.revealed,true);XCTAssertEqual(resumed.engine?.record.attempts.count,0)
        resumed.grade(remembered:false,token:shown.id,now:tomorrow);ready(resumed)
        let one=try XCTUnwrap(resumed.engine).record.attempts
        XCTAssertEqual(one.count,1);XCTAssertFalse(one[0].remembered);XCTAssertEqual(one[0].cardID,shown.cardID)
        XCTAssertEqual(one[0].day,UInt32(try ConceptCalendar.studyDay(tomorrow)))
        XCTAssertEqual(resumed.firstPassRemaining,2)
        let graded=try Data(contentsOf:currentFile)
        resumed.grade(remembered:false,token:shown.id,now:tomorrow)
        XCTAssertEqual(try Data(contentsOf:currentFile),graded)
        s.grade(remembered:true,token:shown.id,now:tomorrow);XCTAssertTrue(s.blocked)
        XCTAssertEqual(try Data(contentsOf:currentFile),graded)
        XCTAssertEqual(try Data(contentsOf:pointer(root,"power")),powerBytes);XCTAssertEqual(try Data(contentsOf:old),sentinel)
    }
    @MainActor func testFamiliarPostponeAndRequeueRemainDistinct() async throws {
        let root=try workspace(),raw=try data("电力系统")
        let s=legacyStore(subject:.power,baseDirectory:root,courseData:raw,now:now);ready(s)
        s.start(now:now);ready(s)
        let a=try XCTUnwrap(s.presentation), firstRef=try XCTUnwrap(s.current).id
        s.postpone(token:a.id,now:now);ready(s);XCTAssertNotEqual(s.presentation?.id,a.id)
        XCTAssertTrue(s.engine?.record.attempts.isEmpty == true)
        let b=try XCTUnwrap(s.presentation), bRef=try XCTUnwrap(s.current).id
        XCTAssertNotEqual(firstRef,bRef)
        s.markFamiliar(token:b.id,now:now);ready(s)
        XCTAssertTrue(s.familiarRefs.contains(bRef)); XCTAssertTrue(s.engine?.record.attempts.isEmpty == true)
        s.requeue(ref:bRef,now:now);ready(s)
        XCTAssertFalse(s.familiarRefs.contains(bRef)); XCTAssertTrue(s.engine?.record.attempts.isEmpty == true)
        let reopened=legacyStore(subject:.power,baseDirectory:root,courseData:raw,now:now);ready(reopened)
        XCTAssertEqual(reopened.engine?.record,s.engine?.record)
    }
    @MainActor func testDamagedOrChangedCourseCannotOverwriteCurrent() async throws {
        let root=try workspace(), course=try data("计算机")
        let s=legacyStore(subject:.computer,baseDirectory:root,courseData:course,now:now);ready(s)
        let url=pointer(root,"computer"), bytes=try Data(contentsOf:url)
        let changed=legacyStore(subject:.computer,baseDirectory:root,courseData:try data("计算机",variant:"?"),now:now)
        XCTAssertTrue(changed.blocked);XCTAssertEqual(try Data(contentsOf:url),bytes)
        let wrong=legacyStore(subject:.power,baseDirectory:root,courseData:course,now:now)
        XCTAssertTrue(wrong.blocked);XCTAssertFalse(FileManager.default.fileExists(atPath:pointer(root,"power").path))
        let broken=Data("{broken".utf8);try broken.write(to:url)
        let reload=legacyStore(subject:.computer,baseDirectory:root,courseData:course,now:now)
        XCTAssertTrue(reload.blocked);XCTAssertNil(reload.engine)
        s.start(now:now);XCTAssertTrue(s.blocked);XCTAssertEqual(try Data(contentsOf:url),broken)
    }
    @MainActor func testWriteFailureBeforeOrAfterRenameDoesNotCount() async throws {
        for afterRename in [false,true] {
            let root=try workspace(), raw=try data("计算机")
            let initial=legacyStore(subject:.computer,baseDirectory:root,courseData:raw,now:now)
            initial.start(now:now);ready(initial);let p=try XCTUnwrap(initial.presentation)
            initial.reveal(token:p.id,now:now);ready(initial)
            let url=pointer(root,"computer"), before=try Data(contentsOf:url)
            let fail=legacyStore(subject:.computer,baseDirectory:root,courseData:raw,now:now) { d,u in
                if afterRename { try DurableFile.write(d,to:u) }
                throw NSError(domain:"SyntheticWriteFailure",code:1)
            };ready(fail)
            fail.grade(remembered:true,token:p.id,now:now);XCTAssertTrue(fail.blocked)
            XCTAssertEqual(fail.engine?.record.attempts.count,0);XCTAssertEqual(try Data(contentsOf:url),before)
            let relaunch=legacyStore(subject:.computer,baseDirectory:root,courseData:raw,now:now)
            ready(relaunch);XCTAssertEqual(relaunch.presentation?.id,p.id);XCTAssertEqual(relaunch.presentation?.revealed,true)
            XCTAssertEqual(relaunch.engine?.record.attempts.count,0)
        }
    }

    @MainActor func testAdditionsKeepLiveTaskAndAppendUnlearnedQuestionOnlyOnce() async throws {
        let root=try workspace(), raw=try data("电力系统"), extra=try supplement(for:raw)
        let old=legacyStore(subject:.power,baseDirectory:root,courseData:raw,now:now)
        old.start(now:now);ready(old)
        old.markFamiliar(token:try XCTUnwrap(old.presentation).id,now:now)
        let recall=try XCTUnwrap(old.presentation)
        old.reveal(token:recall.id,now:now);old.grade(remembered:false,token:recall.id,now:now);ready(old)
        let pending=try XCTUnwrap(old.presentation)
        old.reveal(token:pending.id,now:now);ready(old)
        let url=pointer(root,"power"), before=try Data(contentsOf:url), previous=try XCTUnwrap(old.engine)
        let updated=legacyStore(subject:.power,baseDirectory:root,courseData:raw,supplementData:extra,now:now)
        ready(updated)
        let engine=try XCTUnwrap(updated.engine), newID="refined-power:unit#brief"
        XCTAssertEqual(engine.record.cardIDs,previous.record.cardIDs+[newID])
        XCTAssertEqual(updated.entries.map(\.id),old.entries.map(\.id)+["unit#brief"])
        XCTAssertEqual(updated.entries.last?.group.evidence.detail,"合成讲义第1页")
        XCTAssertTrue(old.supplementRefs.isEmpty);XCTAssertEqual(updated.supplementRefs,["unit#brief"])
        XCTAssertEqual(updated.course?.cards[0].rows.count,4)
        XCTAssertEqual(updated.presentation,old.presentation);XCTAssertEqual(updated.presentation?.revealed,true)
        XCTAssertEqual(updated.familiarRefs,old.familiarRefs);XCTAssertEqual(updated.firstPassRemaining,old.firstPassRemaining+1)
        XCTAssertEqual(engine.record.attempts,previous.record.attempts)
        for id in previous.record.cardIDs { XCTAssertEqual(try engine.packedCard(id:id),try previous.packedCard(id:id)) }
        XCTAssertEqual(try engine.packedCard(id:newID),0)
        XCTAssertEqual(engine.record.contentChanges?.last?.beforeSnapshot,previous.record.snapshot)
        let backup=url.deletingLastPathComponent().appendingPathComponent("before-additions-"+StudySHA256.hex(before)+".json")
        XCTAssertEqual(try Data(contentsOf:backup),before)
        let migrated=try Data(contentsOf:url)
        let resumed=legacyStore(subject:.power,baseDirectory:root,courseData:raw,supplementData:extra,now:now)
        ready(resumed);XCTAssertEqual(try Data(contentsOf:url),migrated)
        XCTAssertEqual(resumed.engine?.record,engine.record)
        old.grade(remembered:true,token:pending.id,now:now);XCTAssertTrue(old.blocked)
        XCTAssertEqual(try Data(contentsOf:url),migrated)
        resumed.grade(remembered:true,token:pending.id,now:now);ready(resumed)
        XCTAssertEqual(resumed.engine?.record.attempts.count,previous.record.attempts.count+1)
        let later=try Data(contentsOf:url)
        let downgrade=legacyStore(subject:.power,baseDirectory:root,courseData:raw,now:now)
        XCTAssertTrue(downgrade.blocked);XCTAssertEqual(try Data(contentsOf:url),later)
        XCTAssertEqual(try Data(contentsOf:backup),before)
    }

    @MainActor func testInvalidOrFailedAdditionLeavesOldJournalAvailableForRetry() async throws {
        let root=try workspace(),raw=try data("电力系统"),extra=try supplement(for:raw)
        let old=legacyStore(subject:.power,baseDirectory:root,courseData:raw,now:now);ready(old)
        let url=pointer(root,"power"), before=try Data(contentsOf:url)
        for invalid in [try supplement(for:raw,ref:"unit#1"),try supplement(for:raw,group:"unknown"),
                        try supplement(for:Data("different".utf8))] {
            let refused=legacyStore(subject:.power,baseDirectory:root,courseData:raw,supplementData:invalid,now:now)
            XCTAssertTrue(refused.blocked);XCTAssertNil(refused.engine)
            XCTAssertEqual(try Data(contentsOf:url),before)
        }
        let failed=legacyStore(subject:.power,baseDirectory:root,courseData:raw,supplementData:extra,now:now) { bytes,destination in
            try DurableFile.write(bytes,to:destination)
            if destination==url { throw NSError(domain:"SyntheticAfterRename",code:1) }
        }
        XCTAssertTrue(failed.blocked);XCTAssertEqual(try Data(contentsOf:url),before)
        let retry=legacyStore(subject:.power,baseDirectory:root,courseData:raw,supplementData:extra,now:now)
        ready(retry);XCTAssertEqual(retry.stats(on:now)?.unintroduced,4)
        let fresh=legacyStore(subject:.power,baseDirectory:try workspace(),courseData:raw,supplementData:extra,now:now)
        ready(fresh);XCTAssertEqual(fresh.engine?.record.cardIDs,retry.engine?.record.cardIDs)
        XCTAssertEqual(fresh.engine?.record.contentChanges?.count ?? 0,0)
    }

    @MainActor func testLearnerFinishedBaseGetsOnlyTheAddedQuestionNext() async throws {
        let root=try workspace(),raw=try data("电力系统"),extra=try supplement(for:raw)
        let base=legacyStore(subject:.power,baseDirectory:root,courseData:raw,now:now)
        base.start(now:now)
        for _ in base.entries { base.markFamiliar(token:try XCTUnwrap(base.presentation).id,now:now) }
        XCTAssertEqual(base.firstPassRemaining,0)
        let grown=legacyStore(subject:.power,baseDirectory:root,courseData:raw,supplementData:extra,now:now)
        ready(grown);XCTAssertEqual(grown.firstPassRemaining,1)
        grown.start(now:now);ready(grown)
        XCTAssertEqual(grown.current?.id,"unit#brief");XCTAssertEqual(grown.presentation?.revealed,false)
        XCTAssertEqual(grown.familiarRefs,base.familiarRefs);XCTAssertTrue(grown.engine?.record.attempts.isEmpty == true)
    }

    @MainActor func testWordingRevisionDoesNotRewriteTheStudyRecord() async throws {
        let root=try workspace(), raw=try twoGroups()
        let extra=try supplement(for:raw)
        let old=legacyStore(subject:.power,baseDirectory:root,courseData:raw,supplementData:extra,now:now)
        ready(old)
        old.start(now:now)
        let shown=try XCTUnwrap(old.current)
        let token=try XCTUnwrap(old.presentation).id
        old.reveal(token:token,now:now)
        let before=try Data(contentsOf:pointer(root,"power"))
        let fix=["ref":shown.id,"oldQ":shown.row.q,"oldA":shown.row.a,"q":shown.row.q,
                  "a":shown.row.a+"。附一处定义。","source":"合成讲义"]
        func patch(anchor:String) throws -> Data {
            try JSONSerialization.data(withJSONObject:["subject":"power","baseSHA256":anchor,
                "additions":[],"revisions":[fix]],options:.sortedKeys)
        }
        let invalid=legacyStore(subject:.power,baseDirectory:root,courseData:raw,supplementData:extra,
                                       wordingData:try patch(anchor:StudySHA256.hex(raw)),now:now)
        XCTAssertTrue(invalid.blocked)
        XCTAssertEqual(try Data(contentsOf:pointer(root,"power")),before)
        let updated=legacyStore(subject:.power,baseDirectory:root,courseData:raw,supplementData:extra,
                                       wordingData:try patch(anchor:StudySHA256.hex(extra)),now:now)
        ready(updated)
        XCTAssertEqual(try Data(contentsOf:pointer(root,"power")),before)
        XCTAssertEqual(updated.presentation,old.presentation)
        XCTAssertEqual(updated.current?.row.a,fix["a"])
        XCTAssertEqual(updated.current?.row.colors.map(\.text),shown.row.colors.map(\.text))
        XCTAssertTrue(updated.supplementRefs.contains(shown.id))
    }

    @MainActor func testNextEditionRestoresPreviouslyGroupedSlotsAndPolishesAnAddedQuestion() async throws {
        let root=try workspace(), raw=try twoGroups()
        let early=try supplement(for:raw)
        var prior=try XCTUnwrap(JSONSerialization.jsonObject(with:early) as? [String:Any])
        let earlyRows=try XCTUnwrap(prior["additions"] as? [[String:Any]])
        let added=try XCTUnwrap(earlyRows.first?["row"] as? [String:Any])
        let ref=try XCTUnwrap(added["ref"] as? String)
        let oldQ=try XCTUnwrap(added["q"] as? String)
        let oldA=try XCTUnwrap(added["a"] as? String)
        let clarification=["ref":ref,"oldQ":oldQ,"oldA":oldA,"q":oldQ,"a":oldA+"，先核条件。","source":"合成示例"]
        prior["revisions"]=[clarification]
        let previous=try JSONSerialization.data(withJSONObject:prior,options:.sortedKeys)
        let last:[String:Any] = ["group":"unit","row":["ref":"unit#latest","q":"怎么判断","a":"看已知条件","kind":"判断","how":"B","note":"","colors":[]]]
        var new=prior
        new["additions"]=earlyRows+[last]
        let current=try JSONSerialization.data(withJSONObject:new,options:.sortedKeys)
        let old=legacyStore(subject:.power,baseDirectory:root,courseData:raw,supplementData:previous,
                                   previousSupplementData:early,now:now);ready(old)
        old.start(now:now)
        let activity=try XCTUnwrap(old.presentation)
        old.reveal(token:activity.id,now:now)
        let saved=try XCTUnwrap(old.engine).record
        XCTAssertTrue(saved.cardIDs.firstIndex(of:"refined-power:"+ref)! < saved.cardIDs.firstIndex(of:"refined-power:other#1")!)
        let replacement=legacyStore(subject:.power,baseDirectory:root,courseData:raw,supplementData:current,
                                           previousSupplementData:previous,earlierSupplementData:early,now:now)
        ready(replacement)
        XCTAssertEqual(replacement.presentation,old.presentation)
        XCTAssertEqual(replacement.engine?.record.cardIDs,saved.cardIDs+["refined-power:unit#latest"])
        XCTAssertEqual(replacement.entries.first(where:{$0.id==ref})?.row.a,oldA+"，先核条件。")
        let reopened=legacyStore(subject:.power,baseDirectory:root,courseData:raw,supplementData:current,
                                        previousSupplementData:previous,earlierSupplementData:early,now:now)
        ready(reopened)
        XCTAssertEqual(reopened.presentation,old.presentation)
        XCTAssertEqual(reopened.engine?.record.cardIDs,replacement.engine?.record.cardIDs)
    }

    @MainActor func testVerifiedPreviousSupplementResumesItsRecordedSlotsAndGrades() async throws {
        let root=try workspace(), raw=try twoGroups()
        func overlay(_ rows:[[String:Any]]) throws -> Data {
            try JSONSerialization.data(withJSONObject:["subject":"power","baseSHA256":StudySHA256.hex(raw),"additions":rows],options:.sortedKeys)
        }
        func addition(_ suffix:String)->[String:Any] {
            ["group":"unit","source":"合成证据","proof":["sourcePage":3],
             "row":["ref":"unit#"+suffix,"q":"检查"+suffix,"a":"比较条件","kind":"判断","how":"B","note":"","colors":[]] as [String:Any]]
        }
        let first=addition("before"), second=addition("after"), oldExtra=try overlay([first]), newExtra=try overlay([first,second])
        let original=legacyStore(subject:.power,baseDirectory:root,courseData:raw,now:now);ready(original)
        let old=legacyStore(subject:.power,baseDirectory:root,courseData:raw,supplementData:oldExtra,now:now);ready(old)
        old.start(now:now)
        old.markFamiliar(token:try XCTUnwrap(old.presentation).id,now:now)
        let next=try XCTUnwrap(old.presentation)
        old.reveal(token:next.id,now:now);old.grade(remembered:false,token:next.id,now:now);ready(old)
        let pending=try XCTUnwrap(old.presentation)
        old.reveal(token:pending.id,now:now)
        let file=pointer(root,"power"), before=try Data(contentsOf:file), oldRecord=try XCTUnwrap(old.engine).record
        var changedSource=first;changedSource["proof"]=["sourcePage":4]
        var alteredBytes=oldExtra;alteredBytes.append(0x0a)
        for (resource,prior) in [(try overlay([changedSource,second]),oldExtra),(try overlay([second,first]),oldExtra),
                                 (try overlay([second]),oldExtra),(newExtra,alteredBytes)] {
            let refused=legacyStore(subject:.power,baseDirectory:root,courseData:raw,supplementData:resource,previousSupplementData:prior,now:now)
            XCTAssertTrue(refused.blocked);XCTAssertEqual(try Data(contentsOf:file),before)
        }
        let updated=legacyStore(subject:.power,baseDirectory:root,courseData:raw,supplementData:newExtra,previousSupplementData:oldExtra,now:now)
        ready(updated)
        XCTAssertEqual(updated.engine?.record.cardIDs,oldRecord.cardIDs+["refined-power:unit#after"])
        XCTAssertEqual(updated.presentation,old.presentation);XCTAssertEqual(updated.familiarRefs,old.familiarRefs)
        XCTAssertEqual(updated.engine?.record.attempts,oldRecord.attempts);XCTAssertEqual(updated.firstPassRemaining,old.firstPassRemaining+1)
        XCTAssertEqual(updated.engine?.record.contentChanges?.last?.beforeSnapshot,oldRecord.snapshot)
        let backup=file.deletingLastPathComponent().appendingPathComponent("before-additions-"+StudySHA256.hex(before)+".json")
        XCTAssertEqual(try Data(contentsOf:backup),before)
        let checkpoint=try Data(contentsOf:file)
        let reopened=legacyStore(subject:.power,baseDirectory:root,courseData:raw,supplementData:newExtra,previousSupplementData:oldExtra,now:now)
        ready(reopened);XCTAssertEqual(try Data(contentsOf:file),checkpoint)
        reopened.grade(remembered:true,token:pending.id,now:now);ready(reopened)
        XCTAssertEqual(reopened.engine?.record.attempts.count,oldRecord.attempts.count+1)
    }
}
#endif
