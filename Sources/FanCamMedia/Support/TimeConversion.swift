import CoreMedia
import FanCamCore

extension VideoTimestamp {
    /// 유효한 숫자 시각이 아니면 nil이다.
    public init?(_ time: CMTime) {
        guard time.isNumeric, time.timescale > 0 else { return nil }
        self.init(value: time.value, timescale: time.timescale)
    }

    public var cmTime: CMTime { CMTime(value: value, timescale: timescale) }
}

extension TimeSpan {
    public var cmTimeRange: CMTimeRange { CMTimeRange(start: start.cmTime, end: end.cmTime) }
}
