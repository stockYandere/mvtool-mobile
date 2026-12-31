# MV Tool Mobile

Android에서 사진·음악·SRT로 뮤직비디오를 만드는 개인용 편집기입니다.
기존 `stockYandere/mvtool`의 모바일 작업은 앞으로 **이 저장소의 main**을 기준으로 이어갑니다.

## 기능

- 사진 전체 맞춤과 검은 여백을 기본 적용하여 세로 그림도 자르지 않고 표시
- **사진 선택 → 배치 → 그리기**에서 직선·대각선·곡선으로 분할
- 나눈 영역을 다시 선택해 계속 분할, 원래 사진을 각 영역에 복사
- 영역별 사진 교체, 실행 취소·다시 실행, 저장·내보내기
- 프로젝트 목록에서 뒤로가기 두 번으로 종료
- SRT 번호별 사진 배치, 전주·간주 구간 별도 배치, 백그라운드 내보내기

## APK 다운로드와 배포

[최신 Release](https://github.com/stockYandere/mvtool-mobile/releases/latest)에서 APK를 받습니다.
새 버전이 main에 반영되면 자동 검증 후 APK와 SHA256SUMS.txt를 Release에 올립니다.
실행 결과는 [Actions](https://github.com/stockYandere/mvtool-mobile/actions)에서 확인합니다.
이미 배포된 버전을 다시 쓰지 않도록 `mobile/pubspec.yaml`의 버전 이름과 빌드 번호를 함께 올립니다.

앱 ID `io.github.stockyandere.mvtool`과 기존 설치 서명을 유지하므로 기존 앱 위에 업데이트할 수 있습니다.
`mobile/android/app/mvtool-sideload.jks`는 기존 공개 저장소에서 쓰던 개인 배포용 키입니다.

## 빌드

- Flutter 3.47.7, Java 21, Android SDK/NDK
- Rust 버전은 `rust-toolchain.toml` 참조
- `rustup target add aarch64-linux-android`
- `cargo install cargo-ndk --locked`
- `mobile`에서 `flutter pub get`, `flutter build apk --release --target-platform android-arm64`

`crates/mv-core`, `mv-media`, `mv-render`, `mv-mobile`은 Android 편집 엔진입니다.
이전 데스크톱 소스와 문서는 호환성과 참고용으로 함께 보관하며, 자동 배포는 Android만 수행합니다.

## 이전 기준

기존 저장소의 통합 소스 커밋 `f6e7115007fa8c4e260268fc27d163e2d80005c9`에 포함된
0.1.14 기능과 테스트를 이전했습니다. 기존 저장소는 삭제하지 않습니다.

## 음악 연출에서 캐릭터 위치 지정

음악 연출에서 **캐릭터 위치**나 가사 오른쪽의 사람 아이콘을 누릅니다. 처음에는 각 컷이 자동 위치입니다. 정사각형을 누르거나 드래그하면 C1의 위치가 지정됩니다. 왼쪽·중앙·오른쪽은 현재 높이를 유지합니다. 여러 인물은 추가 버튼으로 C2부터 지정하며 보드의 캐릭터 순서에 맞춰 주세요.

화살표로 컷을 옮긴 뒤 **이전 컷 복사**를 누르면 직전 그림의 배치를 복사합니다. 개별 해제는 해당 번호의 좌표만 지웁니다. **자동 위치**는 현재 컷 전체를 초기화합니다. 한 명이라도 지정하면 NovelAI의 직접 지정 모드가 켜지며, 같은 그림에서 위치가 없는 인물의 기본 좌표는 중앙입니다. 위치는 생성 구도에 대한 힌트입니다.

같은 기기에서 MV Storyboard를 거쳐 NAI Pocket(R) 0.11.88 이상으로 보내면 Pocket이 해당 연출의 좌표를 읽습니다. 위치만 바꿨다면 기존 보드에서 Pocket으로 다시 전송하세요. 박자나 분할이 바뀌었다면 MVTool에서 연출을 새로 보내세요.
