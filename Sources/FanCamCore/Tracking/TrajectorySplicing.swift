import Foundation

/// 사용자가 대상을 지정한 한 지점. 추적이 끊긴 구간에서 같은 사람을 다시 지정할 때마다 하나씩 늘어난다.
public struct TrackingSeed: Codable, Sendable, Equatable, Identifiable {
    public var timestamp: VideoTimestamp
    public var box: PixelRect

    public var id: VideoTimestamp { timestamp }

    public init(timestamp: VideoTimestamp, box: PixelRect) {
        self.timestamp = timestamp
        self.box = box
    }
}

extension TrackingTrajectory {
    /// `span` 안의 관측과 실패를 `segment`의 것으로 바꾼다. `span` 밖은 그대로 둔다.
    ///
    /// 지정 지점에서 다시 추적한 결과를 기존 경로에 끼워 넣을 때 쓴다.
    /// `span`에 걸친 기존 실패 구간은 `span` 밖에 남는 부분만 남긴다.
    public func replacing(_ span: TimeSpan, with segment: TrackingTrajectory) -> TrackingTrajectory {
        var result = self
        let inserted = segment.observations.filter { span.contains($0.timestamp) }
        result.observations = (observations.filter { !span.contains($0.timestamp) } + inserted).sorted { $0.timestamp < $1.timestamp }

        var kept: [TrackingFailure] = []
        for failure in failures {
            if failure.span.start < span.start {
                let end = min(failure.span.end, span.start)
                if end > failure.span.start { kept.append(TrackingFailure(span: TimeSpan(start: failure.span.start, end: end), reason: failure.reason)) }
            }
            if failure.span.end > span.end {
                let start = max(failure.span.start, span.end)
                if failure.span.end > start { kept.append(TrackingFailure(span: TimeSpan(start: start, end: failure.span.end), reason: failure.reason)) }
            }
        }
        for failure in segment.failures {
            let start = max(failure.span.start, span.start), end = min(failure.span.end, span.end)
            if end > start { kept.append(TrackingFailure(span: TimeSpan(start: start, end: end), reason: failure.reason)) }
        }
        result.failures = kept.sorted { $0.span.start < $1.span.start }
        return result
    }
}

extension Array where Element == TrackingSeed {
    /// `seed`가 맡는 구간. 그 지점부터 다음 지정 지점(없으면 `end`)까지다.
    public func span(of seed: TrackingSeed, end: VideoTimestamp) -> TimeSpan {
        let next = self.map(\.timestamp).filter { $0 > seed.timestamp }.min() ?? end
        return TimeSpan(start: seed.timestamp, end: next)
    }
}

extension TrackingTrajectory {
    /// 사용자가 직접 그린 박스를 키프레임으로 삼아 그 사이를 이어 채운다(tweening).
    ///
    /// 수동 박스마다 앞뒤의 가장 가까운 위치(추적 결과나 다른 수동 박스)까지 박스의 위치와 크기를 시간에 비례해 바꿔 가며
    /// `interval`초 간격의 관측을 만들어 넣는다. 채운 곳의 실패 구간은 지운다.
    ///
    /// - 수동 박스와 수동 박스 사이는 그 사이에 추적 결과가 없으면 거리가 얼마든 잇는다.
    /// - 수동 박스와 추적 결과 사이는 `maximumBridge`초보다 멀면 잇지 않는다.
    /// - 수동 박스는 추적 결과보다 우선한다. 수동 박스의 앞뒤 `blend`초 안에 있는 추적 결과는 버리고 수동 박스에서 이어 간다.
    /// - `gaps`는 사용자가 지운 수동 구간이다. 그 안으로는 잇지 않고 끊긴 구간(실패 구간)으로 남긴다. 양 끝의 수동 박스는 남는다.
    public func filling(
        with manualBoxes: [TrackingSeed], interval: Double, maximumBridge: Double = 10, blend: Double = 0.5, gaps: [TimeSpan] = []
    ) -> TrackingTrajectory {
        fill(with: manualBoxes, interval: interval, maximumBridge: maximumBridge, blend: blend, gaps: gaps).trajectory
    }

    /// 수동 박스가 정하는 구간들. `filling`이 수동 박스에서 이어 채운 곳이며, 겹치거나 맞닿은 것은 하나로 합친다.
    ///
    /// 이웃과 이어지지 않은 수동 박스는 길이가 0인 구간으로 나온다.
    /// 추적된 곳에 놓은 수동 박스는 앞뒤 `blend`초의 추적 결과를 대신하므로, 그 구간이 추적 구간과 겹쳐 나온다.
    public func manualCoverage(
        with manualBoxes: [TrackingSeed], interval: Double, maximumBridge: Double = 10, blend: Double = 0.5, gaps: [TimeSpan] = []
    ) -> [TimeSpan] {
        let filled = fill(with: manualBoxes, interval: interval, maximumBridge: maximumBridge, blend: blend, gaps: gaps).filled
        let points = manualBoxes.map { TimeSpan(start: $0.timestamp, end: $0.timestamp) }
        var merged: [TimeSpan] = []
        for span in (filled + points).sorted(by: { $0.start < $1.start }) {
            if let last = merged.last, span.start <= last.end {
                merged[merged.count - 1].end = max(last.end, span.end)
            } else {
                merged.append(span)
            }
        }
        return merged
    }

    /// `span` 안의 관측과 실패 구간을 지운다. 그곳은 추적하지 않은 곳이 된다.
    public func removing(_ span: TimeSpan) -> TrackingTrajectory {
        replacing(span, with: TrackingTrajectory(target: target))
    }

    private func fill(
        with manualBoxes: [TrackingSeed], interval: Double, maximumBridge: Double, blend: Double, gaps: [TimeSpan]
    ) -> (trajectory: TrackingTrajectory, filled: [TimeSpan]) {
        let step = max(interval, 1.0 / 60)
        let manual = manualBoxes.sorted { $0.timestamp < $1.timestamp }
        guard !manual.isEmpty else { return (self, []) }
        // 수동 박스 바로 옆의 추적 결과는 버린다. 사용자가 그 자리를 직접 정했기 때문이다.
        let tracked = observations.filter { observation in
            !manual.contains { abs(observation.timestamp.seconds(since: $0.timestamp)) <= blend }
        }

        // 기준점: 추적 결과와 수동 박스를 시간순으로 합친 것.
        struct Anchor { var time: VideoTimestamp; var box: PixelRect; var isManual: Bool }
        let anchors = (tracked.map { Anchor(time: $0.timestamp, box: $0.boundingBox, isManual: false) }
            + manual.map { Anchor(time: $0.timestamp, box: $0.box, isManual: true) }).sorted { $0.time < $1.time }

        var added: [TrackingObservation] = []
        var filled: [TimeSpan] = []
        // 사용자가 지운 구간이라 잇지 않은 곳.
        var blocked: [TimeSpan] = []
        for (index, anchor) in anchors.enumerated() where anchor.isManual {
            added.append(TrackingObservation(timestamp: anchor.time, boundingBox: anchor.box, confidence: 1))
            // 뒤쪽 이웃까지 잇는다. 앞쪽은 앞의 기준점이 수동 박스일 때 그쪽에서 이미 이었으므로, 추적 결과일 때만 잇는다.
            var neighbours: [Anchor] = []
            if index + 1 < anchors.count { neighbours.append(anchors[index + 1]) }
            if index > 0, !anchors[index - 1].isManual { neighbours.append(anchors[index - 1]) }
            for neighbour in neighbours {
                let gap = neighbour.time.seconds(since: anchor.time)
                let between = gap > 0 ? TimeSpan(start: anchor.time, end: neighbour.time) : TimeSpan(start: neighbour.time, end: anchor.time)
                // 사용자가 지운 구간에 걸치면 잇지 않는다.
                if gaps.contains(where: { $0.start < between.end && $0.end > between.start }) {
                    blocked.append(between)
                    continue
                }
                // 수동 박스끼리는 거리에 상관없이 잇는다.
                guard neighbour.isManual || abs(gap) <= maximumBridge, abs(gap) > step else {
                    if abs(gap) <= step { filled.append(gap > 0 ? TimeSpan(start: anchor.time, end: neighbour.time) : TimeSpan(start: neighbour.time, end: anchor.time)) }
                    continue
                }
                let count = Int((abs(gap) / step).rounded(.down))
                for number in 1..<max(count, 1) {
                    let fraction = Double(number) * step / abs(gap)
                    let seconds = anchor.time.seconds + gap * fraction
                    added.append(TrackingObservation(
                        timestamp: VideoTimestamp(seconds: seconds, timescale: 60000),
                        boundingBox: anchor.box.interpolated(to: neighbour.box, t: fraction), confidence: 0.5))
                }
                filled.append(gap > 0 ? TimeSpan(start: anchor.time, end: neighbour.time) : TimeSpan(start: neighbour.time, end: anchor.time))
            }
        }

        var result = self
        result.observations = (tracked + added).sorted { $0.timestamp < $1.timestamp }
        // 채운 곳의 실패 구간을 잘라 낸다.
        var remaining = failures
        for span in filled {
            remaining = remaining.flatMap { failure -> [TrackingFailure] in
                var pieces: [TrackingFailure] = []
                if failure.span.start < span.start {
                    pieces.append(TrackingFailure(span: TimeSpan(start: failure.span.start, end: min(failure.span.end, span.start)), reason: failure.reason))
                }
                if failure.span.end > span.end {
                    pieces.append(TrackingFailure(span: TimeSpan(start: max(failure.span.start, span.end), end: failure.span.end), reason: failure.reason))
                }
                return pieces.filter { $0.span.duration > 0.001 }
            }
        }
        // 지운 구간은 끊긴 구간으로 남긴다. 이미 실패 구간인 부분은 겹치지 않게 그 구간을 먼저 잘라 낸다.
        for span in blocked where span.duration > 0.001 {
            remaining = remaining.flatMap { failure -> [TrackingFailure] in
                var pieces: [TrackingFailure] = []
                if failure.span.start < span.start {
                    pieces.append(TrackingFailure(span: TimeSpan(start: failure.span.start, end: min(failure.span.end, span.start)), reason: failure.reason))
                }
                if failure.span.end > span.end {
                    pieces.append(TrackingFailure(span: TimeSpan(start: max(failure.span.start, span.end), end: failure.span.end), reason: failure.reason))
                }
                return pieces.filter { $0.span.duration > 0.001 }
            }
            if !remaining.contains(where: { $0.span == span }) {
                remaining.append(TrackingFailure(span: span, reason: .lost))
            }
        }
        result.failures = remaining.sorted { $0.span.start < $1.span.start }
        return (result, filled)
    }
}

extension TrackingTrajectory {
    /// 관측이 이어지는 구간들. 관측 사이가 `maximumGap`초보다 넓게 비면 다른 구간으로 본다.
    public func trackedSpans(maximumGap: Double) -> [TimeSpan] {
        var spans: [TimeSpan] = []
        for observation in observations {
            if let last = spans.last, observation.timestamp.seconds(since: last.end) <= maximumGap {
                spans[spans.count - 1].end = observation.timestamp
            } else {
                spans.append(TimeSpan(start: observation.timestamp, end: observation.timestamp))
            }
        }
        return spans
    }
}

extension TrackingTrajectory {
    /// 사용자가 비워 둔 구간(공백) 안의 관측과 실패 구간을 뺀다. 원래의 추적 결과는 건드리지 않으므로 공백을 지우면 되살아난다.
    ///
    /// 공백은 일부러 비운 곳이라 끊긴 구간으로 치지 않는다. 공백의 양 끝 시각은 공백에 든다.
    public func excluding(_ blanks: [TimeSpan]) -> TrackingTrajectory {
        guard !blanks.isEmpty else { return self }
        var result = self
        result.observations = observations.filter { observation in
            !blanks.contains { $0.start <= observation.timestamp && observation.timestamp <= $0.end }
        }
        var remaining = failures
        for blank in blanks {
            remaining = remaining.flatMap { failure -> [TrackingFailure] in
                var pieces: [TrackingFailure] = []
                if failure.span.start < blank.start {
                    pieces.append(TrackingFailure(span: TimeSpan(start: failure.span.start, end: min(failure.span.end, blank.start)), reason: failure.reason))
                }
                if failure.span.end > blank.end {
                    pieces.append(TrackingFailure(span: TimeSpan(start: max(failure.span.start, blank.end), end: failure.span.end), reason: failure.reason))
                }
                return pieces.filter { $0.span.duration > 0.001 }
            }
        }
        result.failures = remaining
        return result
    }
}

extension Array where Element == TimeSpan {
    /// 겹치거나 맞닿은 구간을 합쳐 시간순으로 준다. 길이가 없는 구간은 버린다.
    public func merged() -> [TimeSpan] {
        var result: [TimeSpan] = []
        for span in self.filter({ $0.end > $0.start }).sorted(by: { $0.start < $1.start }) {
            if let last = result.last, span.start <= last.end {
                result[result.count - 1].end = Swift.max(last.end, span.end)
            } else {
                result.append(span)
            }
        }
        return result
    }

    /// 이 구간들에서 `holes`와 겹치는 부분을 잘라 낸다.
    public func subtracting(_ holes: [TimeSpan]) -> [TimeSpan] {
        var result = self
        for hole in holes {
            result = result.flatMap { span -> [TimeSpan] in
                guard hole.start <= span.end, hole.end >= span.start else { return [span] }
                var pieces: [TimeSpan] = []
                if span.start < hole.start { pieces.append(TimeSpan(start: span.start, end: hole.start)) }
                if span.end > hole.end { pieces.append(TimeSpan(start: hole.end, end: span.end)) }
                return pieces
            }
        }
        return result
    }
}
