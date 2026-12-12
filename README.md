# CC FTP Server

macOS용 SwiftUI FTP 서버 앱입니다. 외부 라이브러리 없이 Apple Network 프레임워크로 FTP 프로토콜을 직접 구현했습니다.

## 기능

- 메인 윈도우와 메뉴바 아이콘에서 서버 시작·중지
- 공유 폴더 선택 (FTP 루트). 이 폴더 밖으로는 나갈 수 없습니다 (`..`와 심볼릭 링크 차단)
- 사용자 계정: 아이디·비밀번호, 계정마다 읽기 전용 또는 읽기/쓰기
- 익명 접속 (선택, 항상 읽기 전용)
- 접속·로그인·업로드·다운로드 로그 실시간 표시
- 지원 명령: USER, PASS, PWD, CWD, CDUP, LIST, NLST, MLSD, MLST, RETR, STOR, APPE, REST, SIZE, MDTM, DELE, MKD, RMD, RNFR, RNTO, PASV, EPSV, PORT, EPRT, ABOR, FEAT, OPTS UTF8 등

## 빌드

필요한 것: Xcode 15 이상, [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

```bash
cd CC-ftp-server
xcodegen generate
open CCFTPServer.xcodeproj
```

명령줄로 빌드하려면:

```bash
xcodebuild -project CCFTPServer.xcodeproj -scheme CCFTPServer -configuration Release -derivedDataPath build build
open build/Build/Products/Release/CCFTPServer.app
```

## 참고

- 기본 포트는 2121입니다.
- FTP는 암호화되지 않으므로 신뢰할 수 있는 로컬 네트워크에서만 쓰세요 (FTPS 미지원).
- 설정과 계정은 UserDefaults에 저장되며, 비밀번호는 salt를 붙인 SHA256 해시로만 저장됩니다.
- 처음 서버를 시작하면 macOS 방화벽이 들어오는 연결을 허용할지 물을 수 있습니다.
