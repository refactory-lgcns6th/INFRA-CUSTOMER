# 비용 점검표: 코드 구성 ↔ 사용 신청서 v10

코드(main)가 실제로 켜 두는 시간과 수량을 적었다. **단가는 적지 않았다.** 신청서 v10의 단가·시간과 한 줄씩 맞춰 보고, 다르면 "v10과 다른 점"에 적는다.

기간: 2026-12-21(월) 00:00 ~ 2027-01-23(토) 00:00, 33일 = 792시간. 1/23 전체 삭제.
평일: 23일(12/25·1/1 공휴일 제외). 그중 평소 19일, 시연 주간(1/19~1/22) 4일.

| 구분 | 켜 있는 시간 (코드 기준) |
|---|---|
| 상시 | 792시간 |
| 노드 (평일 08:50~18:00) | 하루 9시간 10분 |
| RDS·시연 EC2 (평일 08:40~18:00) | 하루 9시간 20분 |
| 시연 주간 추가분(NAT 2개 등) | 1/19 09:00 ~ 1/23 00:00 ≈ 87시간 |

## 항목별 사용량

| Component | 자원 | 수량 × 시간 | 코드 위치 | v10과 다른 점 |
|---|---|---|---|---|
| eks | EKS 컨트롤 플레인 1.35 (표준 지원) | 1 × 792시간 | `eks.tf` | |
| nodes | Spot t3.large/t3a.large (평소) | 3대 × 9.17시간 × 19일 ≈ 523 인스턴스시간 | `eks.tf`, `schedule.tf` | |
| nodes | 온디맨드 t3.large (시연 주간) | 6대 × 9.17시간 × 4일 ≈ 220 인스턴스시간 | `eks.tf`(`demo_ha`) | 확인 필요: v10에 들어 있는지 |
| nodes | 노드 EBS (gp3, 노드마다) | 노드가 있을 때만 | `eks.tf` | |
| nat | NAT 게이트웨이 (a) | 1 × 792시간 + 처리 데이터(GB) | `network.tf` | |
| nat | NAT 게이트웨이 추가 (b·c, 시연 주간) | 2 × 87시간 | `network.tf`(`demo_ha`) | 확인 필요 |
| nat | 공인 IPv4 (NAT EIP) | 1 × 792 + 2 × 87시간 | `network.tf` | |
| alb | 내부 ALB | 1 × 792시간 + LCU | 앱 Ingress(ALB 컨트롤러) | |
| vpn | Site-to-Site VPN 연결 | 1 × 792시간 | `vpn.tf` | |
| rds | PostgreSQL 16 db.t4g.small 단일 AZ | 9.33시간 × 19일 ≈ 177시간 | `rds.tf`, `schedule.tf` | |
| rds | 같은 인스턴스 Multi-AZ (시연 주간) | 9.33시간 × 4일 ≈ 37시간 (단일 AZ의 약 2배 단가) | `rds.tf`(`demo_ha`) | 확인 필요 |
| rds | RDS 저장 공간·백업(7일) | 792시간 (중지 중에도 과금) | `rds.tf` | |
| demo-onprem | 시연 EC2 t3.large | 9.33시간 × 23일 ≈ 215시간 | `demo_onprem.tf`, `schedule.tf` | |
| demo-onprem | 시연 EC2 EBS gp3 40GB | 792시간 (중지 중에도 과금) | `demo_onprem.tf` | |
| demo-onprem | 공인 IPv4 (시연 EIP) | 1 × 792시간 (중지 중에도 과금) | `demo_onprem.tf` | |
| storage | S3(documents, mirror, audit, loki, sbom), ECR, Secrets Manager 비밀 값 수, Jenkins gp3 10Gi | 사용량 | `s3.tf`, `platform.tf`, `eks_addons.tf` | |
| messaging | SQS | 요청 수 | `messaging.tf` | |
| security | CloudTrail(관리 이벤트), CloudWatch Logs(흐름 로그·제어부 30일), GuardDuty, AWS Backup | 사용량 | `security.tf`, `network.tf` | |
| bedrock | Claude Haiku 5.5 (상위 모델은 설정으로 추가) | 토큰 수 | `bedrock.tf` | |

## 맞춰 볼 질문

- v10 400.94 USD에 시연 주간 추가분(온디맨드 6대, NAT 2개 추가, RDS Multi-AZ)이 들어 있는가?
- 공인 IPv4 요금(NAT EIP, 시연 EIP)이 v10에 따로 있는가?
- 중지 중에도 나가는 비용(RDS 저장 공간, 시연 EC2 디스크·EIP)이 v10에 있는가?
- 예산 경보 250 USD/월의 근거가 400.94 USD인가, 417 USD인가?

실제 비용은 첫 apply 다음 날부터 Cost Explorer의 `Component` 태그로 본다(README "비용").
