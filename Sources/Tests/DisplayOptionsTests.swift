import Foundation
import Testing

@Suite("Popover layout")
struct PopoverLayoutTests {
    typealias S = PopoverLayout.Section

    @Test func everyPresetHasEverySectionOnceAndIsRecognised() {
        for p in PopoverLayout.Preset.allCases {
            let l = PopoverLayout(preset: p)
            #expect(Set(l.entries.map(\.section)) == Set(S.allCases), "\(p)")
            #expect(l.entries.count == S.allCases.count, "\(p)")
            #expect(l.preset == p)
        }
        #expect(Set(PopoverLayout.Preset.allCases.map { PopoverLayout(preset: $0).entries }).count == 3)
    }

    @Test func standardMatchesThePopoverBeforeLayoutsExisted() {
        #expect(PopoverLayout().visibleSections == [.limit, .actions, .keepAwake, .powerFlow, .stats])
    }

    @Test func customisingLeavesThePresetAndApplyingReturnsToIt() {
        var l = PopoverLayout()
        l.setVisible(.history, true)
        #expect(l.preset == nil)
        #expect(l.visibleSections.last == .history)
        l.apply(.minimalist)
        #expect(l.preset == .minimalist && l.visibleSections == [.limit, .actions])
    }

    @Test func movingStaysInBounds() {
        var l = PopoverLayout()
        #expect(!l.canMove(.limit, by: -1))
        l.move(.limit, by: -1)
        #expect(l.entries.first?.section == .limit)
        l.move(.limit, by: 1)
        #expect(l.entries.map(\.section).prefix(2) == [.actions, .limit])
        #expect(!l.canMove(.history, by: 1))
        #expect(!l.canMove(.stats, by: 0))
        l.move(.history, by: 5)
        #expect(l.entries.last?.section == .history)
    }

    @Test func roundTripsThroughJSON() throws {
        var l = PopoverLayout(preset: .powerUser)
        l.move(.history, by: -2)
        l.setVisible(.keepAwake, false)
        let back = try JSONDecoder().decode(PopoverLayout.self, from: try JSONEncoder().encode(l))
        #expect(back == l)
    }

    @Test func decodingIsTolerant() throws {
        func decode(_ json: String) throws -> PopoverLayout { try JSONDecoder().decode(PopoverLayout.self, from: Data(json.utf8)) }
        // Unknown section from a newer version dropped; duplicate keeps its first place; missing ones added hidden.
        let l = try decode(#"[{"section":"stats","visible":true},{"section":"futureWidget","visible":true},{"section":"stats","visible":false},{"section":"limit"}]"#)
        #expect(l.entries.prefix(2).map(\.section) == [.stats, .limit])
        #expect(l.visibleSections == [.stats, .limit])
        #expect(Set(l.entries.map(\.section)) == Set(S.allCases))
        // Nothing usable: the standard layout, never an empty popover.
        #expect(try decode("[]") == PopoverLayout())
        #expect(try decode(#"{"not":"a list"}"#) == PopoverLayout())
    }
}

@Suite("Menu-bar text")
struct MenuBarStyleTests {
    func snap(percent: Int = 72, plugged: Bool = false, mV: Int = 12_000, mA: Int = 0,
              toEmpty: Int? = nil, toFull: Int? = nil) -> BatterySnapshot {
        BatterySnapshot(percent: percent, isPluggedIn: plugged, isCharging: false, voltageMV: mV, amperageMA: mA,
                        minutesToEmpty: toEmpty, minutesToFull: toFull)
    }

    @Test func percentStyles() {
        #expect(MenuBarStyle.iconAndPercent.text(for: snap()) == "72%")
        #expect(MenuBarStyle.percentOnly.text(for: snap()) == "72%")
        #expect(MenuBarStyle.iconOnly.text(for: snap()) == nil)
        for style in MenuBarStyle.allCases { #expect(style.text(for: nil) == nil) }
    }

    @Test func timeLeftUsesTheRightEstimateAndFallsBack() {
        #expect(MenuBarStyle.iconAndTime.text(for: snap(toEmpty: 155)) == "2:35")
        #expect(MenuBarStyle.iconAndTime.text(for: snap(plugged: true, toEmpty: 155, toFull: 9)) == "0:09")
        #expect(MenuBarStyle.iconAndTime.text(for: snap(plugged: true, toEmpty: 155)) == "72%")
        #expect(MenuBarStyle.iconAndTime.text(for: snap(toEmpty: 0)) == "72%")
    }

    @Test func powerIsSignedAndRounded() {
        #expect(MenuBarStyle.iconAndPower.text(for: snap(mV: 12_500, mA: -1_212)) == "\u{2212}15 W")
        #expect(MenuBarStyle.iconAndPower.text(for: snap(mV: 12_500, mA: 2_000)) == "+25 W")
        #expect(MenuBarStyle.iconAndPower.text(for: snap(mV: 12_500, mA: 20)) == "0 W")
        #expect(MenuBarStyle.iconAndPower.text(for: snap(mV: 0, mA: -900)) == "72%")
    }

    @Test func theItemNeverEndsUpEmpty() {
        #expect(!MenuBarStyle.percentOnly.showsIcon(text: "72%"))
        #expect(MenuBarStyle.percentOnly.showsIcon(text: nil))
        #expect(MenuBarStyle.iconOnly.showsIcon(text: nil))
        for style in MenuBarStyle.allCases {
            let text = style.text(for: nil)
            #expect(style.showsIcon(text: text) || text != nil, "\(style)")
        }
    }

    @Test func oldPercentSettingMigrates() {
        #expect(MenuBarStyle.migrated(showPercent: true) == .iconAndPercent)
        #expect(MenuBarStyle.migrated(showPercent: false) == .iconOnly)
    }
}
