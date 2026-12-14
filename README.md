# kFTP

macOS용 SwiftUI FTP 서버 앱입니다. 외부 라이브러리 없이 Apple Network 프레임워크로 FTP 프로토콜을 직접 구현했습니다.

## 기능

앱을 실행하면 첫 화면에서 **서버** 또는 **클라이언트** 모드를 고릅니다. 각 모드의 툴바에 있는 "처음으로" 버튼으로 첫 화면에 돌아갈 수 있습니다 (서버는 중지, 클라이언트는 접속 종료).

### 클라이언트 모드

- 접속 목록(사이트 관리자): 저장한 서버를 더블클릭해 접속. 비밀번호는 macOS 키체인에 저장
- 파일질라 사이트 관리자에서 내보낸 XML 가져오기 (폴더는 풀어서 가져옴, SFTP/FTPS 사이트는 건너뜀)
- 빠른 접속 막대: 호스트·포트·사용자·비밀번호 (사용자를 비우면 익명 접속)
- 내 Mac / 원격 서버 폴더 트리: 화살표로 하위 폴더 펼치기, 더블클릭으로 폴더 이동·파일 전송
- 업로드·다운로드 대기열과 진행률, 폴더 통째로 전송, 덮어쓰기 확인
- 새 폴더, 이름 바꾸기, 삭제(원격) / 휴지통으로 이동(로컬)
- 패시브 모드(EPSV → PASV), MLSD 또는 LIST(Unix/DOS 형식) 목록 해석, UTF-8 한글 이름
- FTP 명령·응답 로그

### 서버 모드

- 메인 윈도우와 메뉴바 아이콘에서 서버 시작·중지 (메뉴바 아이콘은 서버 모드에서만 표시)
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
open kFTP.xcodeproj
```

명령줄로 빌드하려면:

```bash
xcodebuild -project kFTP.xcodeproj -scheme kFTP -configuration Release -derivedDataPath build build
open build/Build/Products/Release/kFTP.app
```

## 참고

- 기본 포트는 2121입니다.
- FTP는 암호화되지 않으므로 신뢰할 수 있는 로컬 네트워크에서만 쓰세요 (FTPS 미지원).
- 설정과 계정은 UserDefaults에 저장되며, 비밀번호는 salt를 붙인 SHA256 해시로만 저장됩니다.
- 처음 서버를 시작하면 macOS 방화벽이 들어오는 연결을 허용할지 물을 수 있습니다.
