import SwiftUI
import AppKit

struct ServerSettingsView: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        Form {
            Section("기본 설정") {
                TextField("포트", value: $state.port, format: .number.grouping(.never))
                    .help("1024 이상 포트를 권장합니다. 기본값은 2121입니다.")

                LabeledContent("공유 폴더") {
                    HStack {
                        Text(state.rootPath)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        Button("변경…") { state.chooseFolder() }
                        Button {
                            state.revealFolder()
                        } label: {
                            Image(systemName: "folder")
                        }
                        .help("Finder에서 열기")
                    }
                }
            }

            Section("접근") {
                Toggle("익명 접속 허용 (읽기 전용)", isOn: $state.allowAnonymous)
                Text("사용자 이름 anonymous 또는 ftp로 비밀번호 없이 접속할 수 있습니다. 업로드·삭제는 막힙니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("접속 주소") {
                let urls = state.connectionURLs
                if urls.isEmpty {
                    Text("네트워크에 연결되어 있지 않습니다.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(urls, id: \.self) { url in
                        HStack {
                            Text(url)
                                .font(.system(.body, design: .monospaced))
                                .textSelection(.enabled)
                            Spacer()
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(url, forType: .string)
                            } label: {
                                Image(systemName: "doc.on.doc")
                            }
                            .buttonStyle(.borderless)
                            .help("주소 복사")
                        }
                    }
                }
                Text("같은 네트워크의 기기에서 FTP 클라이언트(FileZilla, Finder의 '서버에 연결' 등)로 위 주소에 접속하세요. 통신은 암호화되지 않습니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
