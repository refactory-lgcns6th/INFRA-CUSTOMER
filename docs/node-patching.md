# 노드 패치 주기

사내 EKS 노드(관리형 노드 그룹)의 운영체제 패치를 언제, 어떻게 하는지 정한다. 기간은 교육용 계정을 쓰는 1/12~1/22다.

## 지금 구성

| 항목 | 값 | 어디 |
|---|---|---|
| 노드 운영체제 | Amazon Linux 2023, EKS 최적화 AMI(`AL2023_x86_64_STANDARD`) | `eks.tf` |
| AMI 버전 | 노드 그룹을 **만들 때의 권장 버전**. 그 뒤 새 AMI가 나와도 plan·apply로 바뀌지 않는다(모듈 `use_latest_ami_release_version` 기본 false, `release_version` 지정 없음) | `eks.tf` |
| 교체 방식 | 관리형 노드 그룹 순차 교체. 한 번에 33%(6대 중 2대) | `eks.tf` `update_config` |
| 업무 파드 PDB | `maxUnavailable: 1` | venfit-deploy `apps/_template/pdb.yaml` |
| 클러스터 버전 | 1.35 고정(기간 중 올리지 않는다) | `variables.tf` `eks_version` |

## 주기

1. **1/12 apply**: 그날의 권장 AMI로 노드가 만들어진다. 따로 할 일 없음.
2. **1/15(금) 18:00 뒤 Spot → 온디맨드 전환**: 노드 그룹이 새로 만들어지므로 그때의 권장 AMI로 자동으로 바뀐다. 기간 중 정기 패치는 이것 하나로 한다.
3. **그 밖에는 긴급 보안 패치만** 한다. 매주 월요일 아침에 새 AMI가 나왔는지 보고(아래 "확인"), 릴리스 노트에 커널·컨테이너 런타임의 HIGH·CRITICAL 보안 수정이 있을 때만 교체한다.

근거: 기간이 11일뿐이고 노드는 프라이빗 서브넷에만 있다(밖에서 직접 들어올 수 없음). 교체 때마다 파드가 옮겨 다니며 시연이 흔들리는 비용이 크다.

## 확인 (조회만, 누구나)

```bash
# 지금 노드 그룹의 AMI 버전
aws eks describe-nodegroup --cluster-name venfit-customer-a \
  --nodegroup-name "$(aws eks list-nodegroups --cluster-name venfit-customer-a --query 'nodegroups[0]' --output text)" \
  --query 'nodegroup.releaseVersion' --output text

# 지금 권장 버전 (Git Bash에서는 앞에 MSYS_NO_PATHCONV=1을 붙인다. 안 붙이면 /aws/... 경로가 바뀌어 ParameterNotFound가 난다)
aws ssm get-parameter --region ap-northeast-2 \
  --name /aws/service/eks/optimized-ami/1.35/amazon-linux-2023/x86_64/standard/recommended/release_version \
  --query Parameter.Value --output text
```

두 값이 다르면 릴리스 노트(https://github.com/awslabs/amazon-eks-ami/releases)에서 그 버전의 보안 수정을 본다. 2026-12-18 조회 값은 `1.35.11-20261216`이다.

## 교체 방법 (긴급 패치 때, 사람이 한다)

1. **때**: 평일 업무 시간(노드가 6대 켜져 있을 때) 중 시연·발표가 없는 때. 30분~1시간 걸린다.
   - 노드가 0대인 밤(스케줄이 ASG를 0으로 내린 때)에는 하지 않는다. 관리형 노드 그룹 교체는 ASG 크기를 스스로 늘렸다 줄이므로 스케줄과 엉킬 수 있다.
2. **명령**(사람이 실행. AWS를 바꾸는 명령이라 Claude는 실행하지 않는다):
   ```bash
   aws eks update-nodegroup-version --cluster-name venfit-customer-a --nodegroup-name <노드 그룹 이름>
   ```
   버전을 주지 않으면 클러스터 버전(1.35)의 최신 AMI로 바꾼다. Terraform 코드는 고치지 않는다(`release_version`을 관리하지 않으므로 다음 plan에 차이가 생기지 않는다).
3. **진행**: 새 노드를 먼저 띄우고, 옛 노드를 2대씩 비운다(파드 내보내기 → 노드 종료). 파드를 15분 안에 못 내보내면 교체가 실패로 멈춘다(강제로 내보내지 않는다).
4. **확인**: `make precheck-verify` 대신 아래만 본다.
   - `kubectl get nodes -L topology.kubernetes.io/zone`: 6대 Ready, 영역마다 2대
   - `kubectl get pods -A | grep -v Running | grep -v Completed`: 남은 문제 파드 없음
   - Argo CD 앱 모두 Healthy

## 교체 때 영향

- **업무 파드(복제 2개 이상)**: PDB `maxUnavailable: 1`이라 한 번에 하나씩만 내려간다. 2대씩 비워도 같은 앱의 두 파드가 한꺼번에 내려가지 않는다. 서비스는 이어진다.
- **복제 1개인 파드(Valkey 등)**: PDB가 있어도 `maxUnavailable: 1`이라 교체를 막지 않는다. 대신 다른 노드에 다시 뜰 때까지 잠깐 끊긴다. Redis는 영구 저장이 없으므로 캐시가 비워진다.
- **Jenkins 컨트롤러**: 볼륨(gp3 EBS)이 처음 만든 영역에 묶여 있다. 그 영역의 노드 2대가 같이 비워지면 새 노드가 그 영역에 뜰 때까지 Jenkins가 멈춘다. 빌드 중에는 교체하지 않는다.
- **앱 팀 주의**: PDB를 `minAvailable: 1`로 바꾸고 복제를 1개로 두면 그 파드를 내보낼 수 없어 교체가 멈춘다. 공통 틀(`maxUnavailable: 1`)을 그대로 쓴다.

## 확인 필요

- 긴급 패치 판단(HIGH·CRITICAL 보안 수정이 있는가)을 누가 하나? 지금은 인프라 담당이 월요일에 본다고 적었다.
- 교체를 실제로 해 본 적은 없다. 1/15 Spot → 온디맨드 전환이 첫 교체다(노드 그룹을 새로 만드는 방식이라 순차 교체와는 다르다).
