# Messagio Ruby SDK

[![Gem](https://img.shields.io/gem/v/messagio)](https://rubygems.org/gems/messagio)

[한국어](#한국어) · [English](#english)

## 한국어

Ruby 3.1 이상용 서버 SDK입니다. 표준 라이브러리만 씁니다.

[소스 설치와 배포 현황](https://github.com/autopus-ai/messagio-docs) · [실행 예제](https://github.com/autopus-ai/messagio-examples) · [에이전트 스킬](https://github.com/autopus-ai/messagio-skills)

### 설치

아래 명령은 해당 버전이 레지스트리에 등록된 뒤 사용하세요. 등록 전에는 위 소스 설치 안내를 이용하세요.

```sh
gem install messagio
```

### 첫 SMS 보내기

키는 콘솔 → 개발자 → API 키(`<key_id>.<secret>`, 서버에만 보관)에서 만듭니다.

```ruby
require "msgmcp"

client = Msgmcp::Client.new(public_base_url: "https://api.messag.io", p5_base_url: "https://api.messag.io",
                            api_key: ENV.fetch("MESSAGIO_API_KEY"))
sent = client.send_message(sender_id: ENV.fetch("MESSAGIO_SENDER_ID"), recipient: "+821012345678",
                           body: "Hello from Messagio", idempotency_key: "order-123-notice")
puts sent.message_id
```

전체 메서드 목록과 오류·재시도 규칙은 [docs/REFERENCE.md](docs/REFERENCE.md)에 있습니다.

- 문서: https://messag.io/developers
- API: https://api.messag.io
- 버전 정책: 0.x 동안에는 마이너 버전에서 호환되지 않는 변경이 있을 수 있고, CHANGELOG에 적습니다. 1.0.0부터는 SemVer를 따릅니다.
- 보안 문제는 [SECURITY.md](SECURITY.md)의 방법으로 비공개 신고해 주세요.

## English

Server SDK for Ruby 3.1+, standard library only.

[Build from source and check availability](https://github.com/autopus-ai/messagio-docs) · [Examples](https://github.com/autopus-ai/messagio-examples) · [Agent skills](https://github.com/autopus-ai/messagio-skills)

### Install

Use the following instructions once the version is listed in the registry. Until then, use the source guide above.

```sh
gem install messagio
```

### Send your first SMS

Create the key in the console → Developers → API key (`<key_id>.<secret>`, server side only).

```ruby
require "msgmcp"

client = Msgmcp::Client.new(public_base_url: "https://api.messag.io", p5_base_url: "https://api.messag.io",
                            api_key: ENV.fetch("MESSAGIO_API_KEY"))
sent = client.send_message(sender_id: ENV.fetch("MESSAGIO_SENDER_ID"), recipient: "+821012345678",
                           body: "Hello from Messagio", idempotency_key: "order-123-notice")
puts sent.message_id
```

Every method, error and retry rule is listed in [docs/REFERENCE.md](docs/REFERENCE.md).

- Documentation: https://messag.io/developers
- API: https://api.messag.io
- Versioning: while on 0.x a minor release may break compatibility, always noted in the CHANGELOG. From 1.0.0 on the package follows SemVer.
- Report security issues privately as described in [SECURITY.md](SECURITY.md).

## License

Apache License 2.0; see [LICENSE](LICENSE) and [NOTICE](NOTICE). Copyright 2026 주식회사 메시지오 (Messagio Inc.).
