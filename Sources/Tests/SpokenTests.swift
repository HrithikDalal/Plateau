import Foundation
import Testing

@Suite("VoiceOver wording")
struct SpokenTests {
    @Test func unitsAreWords() {
        #expect(Spoken.percent(80) == "80 percent")
        #expect(Spoken.watts(9) == "9 watts" && Spoken.watts(4.5) == "4.5 watts" && Spoken.watts(-1) == "1 watt")
        // A signed figure keeps its sign, hyphen or true minus.
        #expect(Spoken.words("-4.2 W") == "minus 4.2 watts")
        #expect(Spoken.words("\u{2212}4.2 W") == "minus 4.2 watts")
        #expect(Spoken.words("4.2 W") == "4.2 watts")
        #expect(Spoken.words("-0 W") == "0 watts")
        #expect(Spoken.words("92.0%") == "92.0 percent")
        #expect(Spoken.words("9.0 W") == "9 watts")
        #expect(Spoken.words("Unplugged") == "Unplugged")
    }

    @Test func menuBarAndReadout() {
        #expect(Spoken.menuBar(percent: 80, state: "Holding at limit", simulated: false) == "Plateau, 80 percent, Holding at limit")
        #expect(Spoken.menuBar(percent: 64, state: nil, simulated: true) == "Plateau, 64 percent, simulated")
        #expect(Spoken.menuBar(percent: nil, state: nil, simulated: false) == "Plateau")
        #expect(Spoken.readout(percent: 80, state: "Holding at limit", physical: "Plugged in, not charging", time: nil)
                == "80 percent. Holding at limit. Plugged in, not charging.")
        #expect(Spoken.readout(percent: 52, state: "Charging", physical: "Plugged in and charging", time: "1 h 10 min until full")
                == "52 percent. Charging. Plugged in and charging. 1 hour 10 minutes until full.")
    }

    @Test func powerFlowAndStats() {
        #expect(Spoken.powerNode("Charger", display: "9.0 W") == "Charger, 9 watts")
        #expect(Spoken.powerNode("Charger", display: "Unplugged") == "Charger, unplugged")
        #expect(Spoken.powerNode("Battery", display: "-4.0 W", batteryWatts: -4) == "Battery, giving 4 watts")
        #expect(Spoken.powerNode("Battery", display: "+30.0 W", batteryWatts: 30) == "Battery, taking 30 watts")
        #expect(Spoken.powerNode("Battery", display: "Resting", batteryWatts: 0.2) == "Battery, resting")
        #expect(Spoken.stat(title: "Maximum capacity", value: "92.0%", detail: "Filtered 94.8%")
                == "Maximum capacity, 92.0 percent, Filtered 94.8 percent")
        #expect(Spoken.stat(title: "Cycles", value: "191", detail: nil) == "Cycles, 191")
    }

    @Test func chartsStepsAndHints() {
        #expect(Spoken.chart("Battery level", span: "last 24 hours", values: [64, 52, 80], unit: "percent")
                == "Battery level, last 24 hours: from 64 to 80 percent, lowest 52, highest 80.")
        #expect(Spoken.chart("Temperature", span: "last day", values: [], unit: "degrees") == "Temperature, last day: no readings yet.")
        #expect(Spoken.step(2, of: 4, "Discharge to low level", state: "in progress") == "Step 2 of 4, Discharge to low level, in progress")
        #expect(Spoken.gaugeHint(editable: false, range: 80...100).isEmpty)
        #expect(Spoken.gaugeHint(editable: true, range: 80...100).hasSuffix("from 80 to 100 percent."))
    }
}

@Suite("Signed numbers")
struct SignedNumberTests {
    @Test func aMinusIsATrueMinus() {
        #expect(signed("-9.0 W") == "\u{2212}9.0 W")
        #expect(signed("-693 mA") == "\u{2212}693 mA")
        #expect(signed("9.0 W") == "9.0 W")
        #expect(signed("-0.0 W") == "0.0 W", "no sign on zero")
        #expect(Spoken.words(signed("-4.2 W")) == "minus 4.2 watts", "VoiceOver still hears the sign")
    }
}
