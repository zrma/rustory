# Spec: zsh-history

## 배경

- 요청 맥락: `zsh-history` 작업을 시작하기 전에 계획/검증 기준을 고정한다.
- 현재 문제/기회: Zsh 여러 줄 명령이 분할되고 잘못된 메타데이터가 일반 명령을 잘라낸다.

## 계획 스냅샷

- 목표: `zsh-history` 가져오기에서 원래 명령 단위로 필터와 개수 제한을 적용한다.
- 범위: Zsh 파서, 테스트, 사용 안내를 다룬다. 검증 경로에서 발견한 임시 폴더 정리 오류도 별도로 수정한다. 기존 DB와 후속 명령 ID는 유지한다.
- 검증 명령: `scripts/run-manifest-checks.sh --mode quick --work-id zsh-history`.
- 완료 기준: C-체크리스트 항목이 `done` 상태가 되고 검증 명령이 재현 가능하게 남는다.

## 의도 구체화 안내

- 구현 전 배경과 목표의 초기 문구를 실제 문제와 완료 후 관찰 가능한 결과로 구체화한다.
- 영향을 받는 사용자·시스템·운영 경로, 유지할 제약과 이번 작업의 제외 범위를 기록한다.
- 이 안내는 기존 스키마를 보완한다. 초기 게이트 통과만으로 실제 요구사항 확정이나 구현 승인이 성립하지 않는다.

## C-체크리스트

| ID | 상태 | Owner | Verify command | 작업 항목 |
| --- | --- | --- | --- | --- |
| C1 | done | codex | `scripts/run-manifest-checks.sh --mode quick --work-id zsh-history` | 명령 복원과 필터, 제한, 중복 처리 검증 |
| C2 | todo | codex | `scripts/smoke_p2p_local.sh` | 빌드 실패 시 상위 임시 폴더 보존 및 정상 종료 시 작업 폴더 정리 검증 |

## 완료/미완료/다음 액션

- 완료: C1. 가져오기 테스트 및 임시 DB 재가져오기 통과.
- 미완료: C2.
- 다음 액션: 스모크의 정리 시점을 바꾸고 격리된 경로에서 실패와 성공을 검증한다.
- 검증 증거: `scripts/check-todo-readiness.sh docs/todo-zsh-history`, `scripts/check-open-questions-schema.sh --require-closed docs/todo-zsh-history/open-questions.md`.
