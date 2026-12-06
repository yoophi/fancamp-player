import ArgumentParser

@main
struct FanCam: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "fancam",
        abstract: "영상에서 고른 인물을 추적해 그 인물 중심의 영상을 만든다.",
        version: "2026.12.0",
        subcommands: [InfoCommand.self, DetectCommand.self, ScanCommand.self, TrackCommand.self, ExportCommand.self, RunCommand.self, AppearanceCommand.self, SeedCommand.self, RenderCommand.self, MultiCommand.self, CropStatsCommand.self]
    )
}
