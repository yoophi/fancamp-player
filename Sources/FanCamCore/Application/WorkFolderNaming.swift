import Foundation

/// 작업 폴더 안의 파일 이름을 짓는 규칙. 파일을 건드리지 않는 순수한 계산이다.
public enum WorkFolderNaming {
    /// 새 팬캠 문서의 임시 이름. 시작한 날짜와 시각으로 짓는다. 사용자가 저장할 때 이름을 정한다.
    public static func provisionalDocumentName(date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return "팬캠-\(formatter.string(from: date)).\(FanCamProject.fileExtension)"
    }

    /// 영상 이름으로 지은 문서 이름. 저장할 때 제안한다.
    public static func documentName(forVideoNamed videoName: String) -> String {
        let base = (videoName as NSString).deletingPathExtension
        return "\(base).\(FanCamProject.fileExtension)"
    }

    /// 그 이름이 비어 있으면 그대로, 아니면 "이름-2", "이름-3"처럼 번호를 붙인 빈 이름을 준다.
    ///
    /// - Parameter isTaken: 그 이름의 파일이 이미 있는지 알려 준다.
    public static func available(_ name: String, isTaken: (String) -> Bool) -> String {
        guard isTaken(name) else { return name }
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var number = 2
        while true {
            let candidate = ext.isEmpty ? "\(base)-\(number)" : "\(base)-\(number).\(ext)"
            if !isTaken(candidate) { return candidate }
            number += 1
        }
    }
}
