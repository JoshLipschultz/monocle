import XCTest
import CalcKit

final class UnitTests: XCTestCase {
    func testSpecExamples() {
        expect([
            ("5 km in miles", "3.106855961 mi"), ("5km in mi", "3.106855961 mi"),
            ("72 f to c", "22.22222222 °C"), ("3 hours in minutes", "180 min"),
            ("1.5 gb in mb", "1,500 MB"),
        ])
    }

    func testLength() {
        expect([
            ("1 mi in km", "1.609344 km"), ("5 feet in inches", "60 in"), ("6 ft in m", "1.8288 m"),
            ("100 cm in m", "1 m"), ("1 yd in ft", "3 ft"), ("1 nautical mile in km", "1.852 km"),
            ("1 nmi in m", "1,852 m"), ("5 µm in nm", "5,000 nm"), ("5 um in nm", "5,000 nm"),
            ("26.2 miles in km", "42.1648128 km"), ("1 inch in mm", "25.4 mm"),
            ("2 kilometres in metres", "2,000 m"), ("2 Kilometers in Meters", "2,000 m"),
        ])
    }

    func testMass() {
        expect([
            ("1 kg in lb", "2.204622622 lb"), ("1 lb in kg", "0.45359237 kg"), ("16 oz in lb", "1 lb"),
            ("70 kg in stone", "11.02311311 st"), ("1 t in kg", "1,000 kg"), ("500 g in kg", "0.5 kg"),
            ("1 ton in lbs", "2,000 lb"), ("2 pounds in ounces", "32 oz"),
        ])
    }

    func testTemperature() {
        expect([
            ("32 f to c", "0 °C"), ("100 c to f", "212 °F"), ("0 c in k", "273.15 K"),
            ("-40 c in f", "-40 °F"), ("0 k in c", "-273.15 °C"), ("20 °c in °f", "68 °F"),
            ("98.6 fahrenheit in celsius", "37 °C"), ("300 kelvin to f", "80.33 °F"),
            ("20 °C to °F", "68 °F"),
            // Spaced and worded degrees: the degree belongs to the unit, it is not an angle.
            ("72° F to C", "22.22222222 °C"), ("72 ° F to C", "22.22222222 °C"), ("20° C in F", "68 °F"),
            ("20 degrees celsius in fahrenheit", "68 °F"), ("100 degrees fahrenheit in celsius", "37.77777778 °C"),
            ("350 degrees f in c", "176.6666667 °C"), ("20 deg c in f", "68 °F"), ("1 degree c in k", "274.15 K"),
            ("0 degrees kelvin in c", "-273.15 °C"), ("20° C", "20 °C"),
            // Still an angle when no temperature unit follows.
            ("sin(90°)", "1"), ("sin(30 deg)", "0.5"), ("180 degrees", "3.141592654"), ("5 deg in f", nil),
        ])
    }

    func testTime() {
        expect([
            ("1 day in hours", "24 h"), ("1 week in days", "7 d"), ("90 min in h", "1.5 h"),
            ("1 h + 30 min in min", "90 min"), ("2.5 hours in seconds", "9,000 s"),
            ("1 year in days", "365.2425 d"), ("1500 ms in s", "1.5 s"), ("1 hr in mins", "60 min"),
        ])
    }

    func testData() {
        expect([
            ("1 gib in mib", "1,024 MiB"), ("8 bits in bytes", "1 B"), ("1 gb in mib", "953.67431640625 MiB"),
            ("100 Mb in MB", "12.5 MB"),           // capital M, small b: megabits
            ("100 mb in gb", "0.1 GB"), ("1 tb in gb", "1,000 GB"), ("1 kib in b", "1,024 B"),
            ("1 megabyte in kilobytes", "1,000 kB"), ("1 gbit in mb", "125 MB"),
        ])
    }

    func testAreaAndVolume() {
        expect([
            ("1 acre in m2", "4,046.8564224 m²"), ("1 m2 in sq ft", "10.76391042 ft²"),
            ("1 m² in ft²", "10.76391042 ft²"), ("1 ha in acres", "2.471053815 acre"),
            ("100 square feet in square meters", "9.290304 m²"), ("1 km2 in ha", "100 ha"),
            ("1 sqft in sq in", "144 in²"),
            ("1 gal in l", "3.785411784 L"), ("8 fl oz in ml", "236.5882365 mL"),
            ("1 cubic meter in liters", "1,000 L"), ("1 m³ in l", "1,000 L"), ("1 m3 in ft3", "35.31466672 ft³"),
            ("2 cups in tbsp", "32 tbsp"), ("1 tbsp in tsp", "3 tsp"), ("500 ml in l", "0.5 L"),
            ("1 fluid ounce in ml", "29.5735295625 mL"),
        ])
    }

    func testSpeed() {
        expect([
            ("100 km/h in mph", "62.13711922 mph"), ("90 km/h in m/s", "25 m/s"),
            ("60 mph in km/h", "96.56064 km/h"), ("10 m/s in km/h", "36 km/h"),
            ("1 knot in km/h", "1.852 km/h"), ("100 kph in mph", "62.13711922 mph"),
        ])
    }

    func testInAsInchesVersusKeyword() {
        expect([
            ("5 in in cm", "12.7 cm"), ("5 in to cm", "12.7 cm"), ("12 in + 12 in in ft", "2 ft"),
            ("5 km in in", "196,850.3937 in"), ("5 in * 2", "10 in"),
            ("5 in cm", nil),                      // a bare number cannot be converted
        ])
    }

    func testArithmeticWithUnits() {
        expect([
            ("5 km + 300 m", "5.3 km"), ("5 km + 300 m in m", "5,300 m"), ("2 * 3 km", "6 km"),
            ("3 km * 2", "6 km"), ("10 km / 2", "5 km"), ("10 km / 2 km", "5"), ("1 km / 500 m", "2"),
            ("5 km - 500 m", "4.5 km"), ("-5 km in m", "-5,000 m"), ("(2+3) km in m", "5,000 m"),
            ("50 km + 10%", "55 km"), ("5 km + 3", "8 km"), ("abs(-5 km)", "5 km"),
            ("max(1 km, 1500 m)", "1.5 km"), ("min(1 km, 1500 m)", "1 km"),
            ("5 km in m in cm", "500,000 cm"), ("5 km as m", "5,000 m"), ("5 km -> m", "5,000 m"),
            ("5 km → m", "5,000 m"), ("1.5e3 m in km", "1.5 km"), ("1,500 m in km", "1.5 km"),
        ])
    }

    func testIncompatibleOrUnsupportedUnitOperations() {
        expect([
            ("5 km in kg", nil), ("5 km + 3 kg", nil), ("5 km * 2 km", nil), ("2 / (5 km)", nil),
            ("5 km ^ 2", nil), ("sqrt(4 km)", nil), ("5 km !", nil), ("max(1 km, 5)", nil),
            ("5 km km", nil), ("5 km in furlongs", nil), ("5 km in xyz + 1", nil),
            ("5 km in mil", "5 km"),               // a short unknown word at the end: still typing
            ("5 km % 2 km", nil), ("km", nil), ("5 km 5", nil),
            ("(1+2) / (5 km)", nil), ("100 km / 2 h", nil), ("1/(2 cup)", nil),
        ])
        XCTAssertEqual(en.evaluate("5 km in mil")?.isPartial, true)
    }

    /// "1/2 cup" is half a cup: a plain number divided by number-with-unit
    /// is a fraction of that unit (there are no compound units to mean
    /// anything else). Parentheses around the denominator keep it a divisor.
    func testFractionOfAUnit() {
        expect([
            ("1/2 cup", "0.5 cup"), ("1/2 cup in ml", "118.29411825 mL"), ("1/4 lb in g", "113.3980925 g"),
            ("3/4 in in mm", "19.05 mm"), ("2 / 5 km", "0.4 km"), ("1 + 1/2 cup", "1.5 cup"),
            ("3 * 1/2 cup in tbsp", "24 tbsp"), ("1/3 cup in ml", "78.8627455 mL"), ("6/2 km in m", "3,000 m"),
            ("10 km / 2 km", "5"), ("10 km / 2", "5 km"), ("1/(2 cup)", nil), ("1/0 cup", nil),
        ])
    }

    func testBareQuantitiesAreTrivial() {
        for q in ["5 km", "5 in", "3 d", "42", "-42", "1,234", "€20", "100 usd"] {
            XCTAssertEqual(en.evaluate(q)?.isTrivial, true, q)
        }
        for q in ["5 km in m", "2+2", "5!", "20%", "=pi", "sqrt 4"] {
            XCTAssertEqual(en.evaluate(q)?.isTrivial, false, q)
        }
    }
}
