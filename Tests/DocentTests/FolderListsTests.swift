import Foundation
import Testing
@testable import Docent

/// 按课程文件夹记下的置顶课件、展开着的文件夹（v2.3）。
@Suite("置顶和展开状态")
struct FolderListsTests {
    @Test("设成空列表时去掉这一项；读写 UserDefaults")
    func subscriptAndStorage() throws {
        var lists = FolderLists()
        lists["/c/A"] = ["/c/A/1.pdf", "/c/A/2.pdf"]
        lists["/c/B"] = ["/c/B/x.pdf"]
        lists["/c/B"] = []
        #expect(lists.has("/c/A"))
        #expect(!lists.has("/c/B"))
        #expect(lists["/c/B"] == [])

        let defaults = try #require(UserDefaults(suiteName: "FolderListsTests-\(UUID().uuidString)"))
        lists.save("pins", to: defaults)
        #expect(FolderLists.load("pins", from: defaults) == lists)
        #expect(FolderLists.load("missing", from: defaults) == FolderLists())
    }

    @Test("课程文件夹改名：键和里面的课件路径一起改")
    func relocateCourseFolder() {
        var remap = PathRemap()
        remap.add(file: "/u/SOE201/Tutorial/Lab07/Note.pdf", to: "/u/SOE201/Lab/Lab07/Note.pdf")
        remap.exists = { ["/u/SOE201/Lab", "/u/SOE201/Lab/Lab07/Note.pdf", "/u/SOE201/Lab/Lab08/Other.pdf"].contains($0) }
        let lists = FolderLists(["/u/SOE201/Tutorial": ["/u/SOE201/Tutorial/Lab07/Note.pdf", "/u/SOE201/Tutorial/Lab08/Other.pdf"],
                                 "/u/ICT2": ["/u/ICT2/w1.pdf"]])
        let moved = lists.relocated(using: remap, entry: remap.file)
        #expect(moved.lists == ["/u/SOE201/Lab": ["/u/SOE201/Lab/Lab07/Note.pdf", "/u/SOE201/Lab/Lab08/Other.pdf"],
                                "/u/ICT2": ["/u/ICT2/w1.pdf"]])
    }

    @Test("只改了课件名：键不变，那一项换成新路径，顺序不变")
    func relocateRenamedDeck() {
        var remap = PathRemap()
        remap.add(file: "/u/C/Lecture 9.pdf", to: "/u/C/Lecture09.pdf")
        remap.exists = { _ in false }
        let lists = FolderLists(["/u/C": ["/u/C/a.pdf", "/u/C/Lecture 9.pdf", "/u/C/b.pdf"]])
        #expect(lists.relocated(using: remap, entry: remap.file).lists == ["/u/C": ["/u/C/a.pdf", "/u/C/Lecture09.pdf", "/u/C/b.pdf"]])
    }

    @Test("两个键改成同一个时合并，去掉重复")
    func relocateMerges() {
        var remap = PathRemap()
        remap.add(file: "/u/Old/x.pdf", to: "/u/New/x.pdf")
        remap.exists = { ["/u/New", "/u/New/x.pdf", "/u/New/sub"].contains($0) }
        let lists = FolderLists(["/u/Old": ["/u/Old/sub"], "/u/New": ["/u/New/sub", "/u/New/other"]])
        let moved = lists.relocated(using: remap, entry: remap.folder)
        #expect(Set(moved["/u/New"]) == ["/u/New/sub", "/u/New/other"])
        #expect(moved["/u/New"].count == 2)
        #expect(!moved.has("/u/Old"))
    }
}
