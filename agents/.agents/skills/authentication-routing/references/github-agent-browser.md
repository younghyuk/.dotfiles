# GitHub 첨부와 전용 브라우저 인증

## PR·이슈·댓글에 파일을 첨부할 때

사용자가 승인한 저장소·대상·파일 범위에서 현재 경로의 공식 GitHub CLI를 우선한다. 전용 브라우저가 로그아웃돼 있어도 CLI 인증은 별개다. 이전 작업 폴더의 실행 파일이나 특정 버전에 의존하지 않는다.

1. `command -v gh`와 `gh --version`을 확인한다. 실제 명령의 도움말(예: `gh pr edit --help`)에서 `--attach` 지원을 확인한다. `gh api repos/OWNER/REPO --jq .permissions.push`로 기존 계정의 대상 저장소 권한을 확인한다. 첨부에는 push 권한이 필요하다.
2. 기존 PR은 쓰기 직전에 `gh pr view NUMBER -R OWNER/REPO --json body,headRefOid,updatedAt`로 본문과 HEAD를 다시 읽고 기존 수정·릴리즈 노트를 보존한다. 기존 첨부와 겹치지 않게 한 담당자만 갱신한다. HEAD나 화면에 영향을 주는 기준판이 바뀌면 증거를 재확인한다.
3. 개인정보·비밀이 없는 검수된 파일만 사용한다. 아래 예시는 현재 폴더에 최신 본문을 병합한 `body.md`와 PNG 두 장이 있는 경우다. 본문에는 일반 이미지 문법으로 위치를 지정하고, 같은 경로를 파일마다 한 번씩 인자로 준다.

   ```markdown
   | 변경 전 | 변경 후 |
   | --- | --- |
   | ![재고 변경 전](./before.png) | ![재고 변경 후](./after.png) |
   ```

   ```sh
   gh pr edit "$number" --repo "$repo" --body-file ./body.md \
     --attach ./before.png --attach ./after.png
   ```

   새 PR은 `gh pr create`, 이슈는 `gh issue create` 또는 `gh issue edit`, 댓글은 해당 `comment` 명령에도 같은 방식을 쓴다. [GitHub 공식 첨부 안내](https://docs.github.com/en/github-cli/github-cli/attaching-files-with-github-cli)에 따라 본문에 참조한 이미지는 해당 자리에서 GitHub URL로 바뀐다. 참조하지 않은 첨부는 끝에 추가된다.
4. **종료 코드와 관계없이** 원격 본문을 다시 읽는다. 오류·시간 초과에도 일부가 이미 게시될 수 있다. 성공한 URL과 다른 사람의 수정을 보존하고 누락·실패한 파일만 다시 첨부한다. 생성 결과가 불명확하면 기존 PR·이슈·댓글부터 찾는다. 같은 실패가 반복되면 원인을 남기고 중복 실행을 멈춘다.
5. GitHub에서 렌더링된 본문(또는 GraphQL `bodyHTML`)의 전후 위치·라벨·개수와 원본 접근을 확인한다. 비공개 첨부는 GitHub 커넥터의 `download_user_content`에 원본 첨부 URL과 해당 PR·댓글의 `source_url`을 전달해 확인할 수 있다. 서명 URL·인증 정보는 기록하지 않는다. 로컬 경로·미치환 표시·중복 첨부가 남으면 보완한다.

CLI 기능이 없으면 먼저 PATH와 사용 가능한 승인 버전을 확인한다. CLI로 처리할 수 없고 웹 첨부가 허용된 경우에만 아래 전용 프로필로 필요한 부분을 처리한다. 권한 거절을 다른 계정이나 토큰으로 우회하지 않는다. 실제 인증이 필요하면 필요한 사용자 동작과 영향을 받는 작업만 보고한다.

## 기본 구성

GitHub 화면 조작이 필요한 작업에는 일반 Chrome 프로필과 분리된 persistent `agent-browser` 프로필을 사용한다.

- 프로필 경로: `~/.agent-browser/profiles/github-agent`
- 브라우저 세션 이름 예시: `github-independent`
- Chrome의 `dev-agent` 프로필과는 별개의 저장 공간이다.
- 이 프로필은 PC별 로컬 상태다. dotfiles, Git 저장소, 백업 파일에 복사하거나 커밋하지 않는다.

최초 설정은 headed 브라우저에서 사용자가 직접 한다.

```bash
agent-browser --session github-independent \
  --profile ~/.agent-browser/profiles/github-agent \
  --headed open https://github.com/login
```

사용자가 GitHub 로그인, 2FA, passkey, 조직 SSO를 완료한 뒤 GitHub 화면이 로그인 상태인지 확인한다. 비밀번호·OTP·복구 코드를 채팅이나 명령 인자로 받지 않는다. 이후 같은 `--profile`을 지정하면 브라우저가 재시작되어도 해당 프로필의 로그인 상태를 재사용할 수 있다.

## 작업별 선택

`gh auth status`로 이미 승인된 CLI 인증을 확인할 수 있다. PR·이슈·체크 상태처럼 구조화된 데이터만 필요하면 `gh` 또는 공식 GitHub 커넥터를 우선한다. 브라우저 프로필을 CLI 인증으로 변환하지 않는다.

다음 작업에는 전용 프로필을 사용한다.

- CLI 첨부를 지원하지 않아 GitHub 웹 UI에서 파일을 올려야 할 때
- GitHub에서 보이는 화면을 확인하거나 스크린샷을 남겨야 할 때
- 웹 UI의 렌더링·권한·상호작용을 검증해야 할 때

파일 업로드 후에는 PR 본문에서 이미지가 실제로 렌더링되는지, before/after 라벨과 순서가 맞는지 확인한다. 파일 경로만 본문에 남아 있는 상태를 성공으로 간주하지 않는다.

## 재인증과 사용자 개입

프로필에서 로그인 화면, 2FA, passkey, SSO, CAPTCHA, 계정 선택 또는 권한 승인 화면이 나오면 자동화가 멈춘 지점에서 사용자에게 화면 조작을 요청한다. 사용자가 완료했다고 알려주면 같은 프로필에서 작업을 재개한다.

다음 행동은 하지 않는다.

- 쿠키, local storage, IndexedDB, 세션 토큰, 인증 헤더, HAR, 프로필 디렉터리를 읽거나 출력한다.
- 브라우저 세션을 PAT·API token·Git credential로 변환한다.
- 로그인된 세션을 이용해 새 자격 증명이나 더 넓은 scope를 자동 발급한다.
- 프로필 상태를 `--restore`용 파일이나 다른 프로세스에 넘긴다.
- 로그인 문제를 해결하려고 다른 Chrome 프로필의 상태를 복사한다.

1Password credential provider나 기타 브라우저 플러그인은 기본 경로가 아니다. 별도로 설치·승인된 경우에도 vault 비밀번호나 secret 값을 명령 인자·로그로 전달하지 않고, 필요한 입력은 사용자가 공식 화면에서 처리한다.

## 사용자의 기존 Chrome을 붙여야 하는 경우

이미 열린 Chrome `dev-agent` 세션에 의존하는 작업은 사용자가 그 세션을 사용하라고 명시한 경우에만 수행한다. 이것은 전용 `agent-browser` 프로필을 재사용하는 것과 다른 경로다.

Chrome 원격 디버깅 연결에서 `Allow remote debugging` 대화가 반복되거나 자동 연결 endpoint가 맞지 않는 오류가 나오면 승인 대화를 무한히 재시도하지 않는다. 전용 프로필로 전환하거나, 사용자가 명시적으로 live attach를 요청하고 Chrome이 승인된 디버깅 endpoint를 제공하는 경우에만 그 연결을 진단한다. 작업 후 원격 디버깅을 계속 켜 둘 필요가 없으면 끈다.

## 참고 문서

- [agent-browser authentication](https://github.com/vercel-labs/agent-browser/blob/main/skill-data/core/references/authentication.md)
- [agent-browser security](https://agent-browser.dev/security)
