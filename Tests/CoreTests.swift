import Foundation

@main
struct CoreTests {
    @MainActor static func main() async throws {
        for host in ["127.0.0.1", "8.8.8.8", "192.168.0.01", "192.168.0.1/abc", "172.32.0.1",
                     "10.0.1.256", "10.0.0.1:80", "::1", "host.invalid", "10.0.0.1\n"] {
            precondition(!TVAddress.isPrivateIPv4(host))
        }
        for host in ["192.168.2.12", "10.0.0.1", "172.16.0.3", "172.31.1.4"] {
            precondition(TVAddress.isPrivateIPv4(host))
        }
        for url in ["ws://10.0.0.1:8002", "wss://127.0.0.1:8002", "wss://user@10.0.0.1:8002",
                    "wss://192.168.0.1:9000"] {
            do {
                try await LocalTVSocket().open(url: URL(string: url)!, pin: nil, timeout: 1)
                fatalError("Unexpected open")
            } catch let error as URLError { precondition(error.code == .badURL) }
        }
        func kind(_ type: String, _ data: [String:String]) -> String? {
            TVAdvertisement(type: "_\(type)._tcp.", name: "Lounge", txt: data)?.kind
        }
        precondition(kind("companion-link", ["rpMd": "AppleTV14,1"]) == "apple")
        precondition(kind("companion-link", ["rpmd": "AppleTV14,1"]) == "apple")
        precondition(kind("companion-link", ["rpMd": "iPhone16,1"]) == nil)
        precondition(kind("airplay", ["manufacturer": "Samsung"]) == "samsung")
        precondition(kind("airplay", ["model": "LG webOS TV"]) == "lg")
        precondition(kind("airplay", ["model": "MacBookPro"]) == nil)
        precondition(kind("viziocast", [:]) == "vizio")
        precondition(kind("androidtvremote2", [:]) == "google")

        let old: TVLibrary.Row = ["session": ["host": "10.0.0.2", "fingerprint": "mock"],
                                  "id": "a", "model": "Sony"]
        var list = try TVLibrary(record: old)
        precondition(list.hasGoogleTV && list.otherDevices.isEmpty)
        let new: TVLibrary.Row = ["session": ["host": "10.0.0.3", "brand": "apple"],
                                  "id": "apple", "model": "Apple TV", "credentials": ["credentials": "mock"]]
        try list.save(new)
        try list.save(new)
        precondition(list.currentForUI?["credentials"] == nil && list.rows.count == 2)
        let data = try JSONSerialization.data(withJSONObject: list.record)
        var restored = try TVLibrary(record: JSONSerialization.jsonObject(with: data) as! TVLibrary.Row)
        try restored.select(host: "10.0.0.2")
        precondition(restored.otherDevices == [["host": "10.0.0.3", "model": "Apple TV"]])
        restored.forgetCurrent()
        precondition(!restored.hasGoogleTV && restored.active?["credentials"] != nil)

        let input = try TVMessages.key("Input")
        let back = try TVMessages.key("Return")
        precondition(input == Data([82,5,8,178,1,16,3]) && back == Data([82,4,8,4,16,3]))
        let toggle = try TVMessages.key("PlayPause")
        precondition(toggle == Data([82,4,8,85,16,3]))
        var buffer = TVMessages.frame(input).prefix(3)
        let incomplete = try TVMessages.takeFrame(&buffer)
        precondition(incomplete == nil && buffer.count == 3)
        buffer.append(contentsOf: TVMessages.frame(input).dropFirst(3))
        buffer.append(TVMessages.frame(back))
        let a = try TVMessages.takeFrame(&buffer)
        let b = try TVMessages.takeFrame(&buffer)
        precondition(a == input && b == back && buffer.isEmpty)
        print("Private addresses, discovery, pairing migration, switching and Google TV framing passed.")
    }
}
