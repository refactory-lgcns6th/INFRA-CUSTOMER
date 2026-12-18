# 사전 점검 시험 매니페스트

`scripts/precheck/30_verify.sh`가 `__이름__` 자리를 terraform 출력 값으로 바꿔 적용하고, `90_destroy.sh`가 지운다.
앱 팀 이미지 없이 돌도록 **공개 이미지만** 쓴다(태그는 2026-12-17 레지스트리에서 확인).

| 파일 | 무엇을 보나 | 이미지 |
|---|---|---|
| `namespaces.yaml` | 시험용 네임스페이스와 IRSA 서비스 계정(`venfit-agent:agent`, `venfit-app:secret-reader`) | - |
| `bedrock-test.yaml` | 에이전트 역할로 Haiku 5.5 호출 1회, 허용 안 한 모델(Sonnet 5.5) 거부 | `public.ecr.aws/aws-cli/aws-cli:2.44.2` |
| `external-secret.yaml` | `secret-reader` + SecretStore로 비밀 값 `central` 가져오기 | - |
| `erp-reach.yaml` | `venfit-erp`에서 VPN 너머 시연 ERP 포트에 닿는지 | `public.ecr.aws/docker/library/busybox:1.38.0` |
| `build.yaml` | Jenkins 빌드 파드 틀(`venfit-build`)과 같은 방식으로 BuildKit rootless가 노드(AL2023)에서 특권 없이, AWS 권한 없이(서비스 계정 토큰 없음) 빌드(RUN 한 줄)해 이미지 파일로 내보내는지. 푸시는 `ecr-push.yaml`이 확인 | `moby/buildkit:v0.35.2-rootless`, `busybox:1.38.0` |
| `network-policy.yaml` | VPC CNI 네트워크 정책이 막는지: 네임스페이스 `precheck-netpol`에서 라벨 있는 파드만 서버에 닿고, 라벨 없는 파드와 나가는 방향을 DNS만 연 파드는 막힌다 | `public.ecr.aws/docker/library/busybox:1.38.0` |
| `ecr-push.yaml` | Jenkins 에이전트 서비스 계정(`cicd:jenkins-push`)으로 ECR에 이미지 푸시 | `aws-cli:2.44.2`, `gcr.io/go-containerregistry/crane:v0.22.1` |
| `link-test.yaml` | 중앙 연결 시험(`50_link.sh`): Secret `precheck-central` 값으로 중앙 배포 API 호출, manifest 서명 확인, 신호 1건. 코드는 `precheck/link/link_test.py`(ConfigMap) | `public.ecr.aws/docker/library/python:3.13.18-alpine` |
| `argocd-app/` | 테스트 앱(busybox httpd, root 아님, 8080) + 내부 ALB Ingress. Argo CD가 이 폴더를 main에서 읽는다 | 푸시한 ECR 이미지(원본 `public.ecr.aws/docker/library/busybox:1.38.0`) |
| `argocd-application.yaml` | 위 폴더를 배포하는 Argo CD Application. 이미지는 `kustomize.images`로 ECR 주소를 넣는다 | - |

모든 시험 파드는 root가 아닌 사용자(65534, BuildKit은 이미지 사용자 1000)로, 읽기 전용 루트 파일 시스템으로 돈다(쓰기는 `/tmp` 등 emptyDir). BuildKit 빌드 컨테이너만 공식 예시대로 seccomp·AppArmor를 풀고 권한 상승 막기를 두지 않는다(rootlesskit이 사용자 이름공간을 만든다). 보안 설정 검사(Trivy) 기준.
