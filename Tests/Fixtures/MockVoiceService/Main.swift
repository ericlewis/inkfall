import InkfallCLI

@main
enum MockVoiceService {
    static func main() {
        InkfallCLI.run(routeProvider: MockHeadphones.provider)
    }
}
