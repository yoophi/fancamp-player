import Darwin

public enum ProcessMemory {
    /// 프로세스가 지금까지 쓴 상주 메모리의 최댓값(바이트).
    public static var peakResidentBytes: Int {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Int(usage.ru_maxrss)   // macOS에서는 바이트 단위다.
    }
}
