# 이미지 빌드 (Jenkins `venfit-build` 파드 틀)

앱 레포(BE·FE·AGENT·ERP 어댑터 등)의 Jenkinsfile이 이미지를 빌드해 ECR에 올리고 SBOM을 남기는 방법. 파드 틀은 이 레포 `eks_addons.tf`가 Jenkins Helm 설정(`additionalAgents.venfit-build`)으로 넣는다.

## 결정

| 항목 | 정한 것 | 이유 |
|---|---|---|
| 빌더 | **BuildKit rootless** `moby/buildkit:v0.35.2-rootless` | 특권(privileged)·Docker 소켓 없이 빌드한다. Kaniko(GoogleContainerTools/kaniko)는 2025-06에 보관(archived)되어 관리가 끝났다 |
| ECR 로그인 | `aws` 컨테이너가 IRSA(`cicd:jenkins-push`)로 토큰을 받아 `/docker-config/config.json`에 쓴다 | 장기 액세스 키 없음. 권한은 벤핏 앱 ECR 저장소 푸시·당기기와 S3 `sbom` 쓰기뿐 |
| SBOM | `trivy` 컨테이너(0.77.0, CI와 같은 버전)가 올린 이미지로 CycloneDX를 만들고 `aws`가 S3 `sbom`에 올린다 | 아키텍처 5단계. 클러스터 안 Trivy Operator는 SBOM을 만들지 않는다(venfit-deploy) |
| 취약점 | 같은 `trivy`로 HIGH·CRITICAL 목록을 남긴다. **지금은 빌드를 막지 않는다**(`--exit-code 0`) | 차단 기준과 예외 승인자는 팀이 정한다(확인 필요) |

## 파드 구성

| 컨테이너 | 하는 일 | 보안 |
|---|---|---|
| `jnlp` | Jenkins 연결(차트 기본) | 차트 기본 |
| `buildkit` | `buildkitd`가 떠 있고, `buildctl`로 빌드·푸시 | 사용자 1000, 루트 파일 시스템 읽기 전용. **seccomp·AppArmor 풀림**, 권한 상승 막기 없음(rootlesskit이 사용자 이름공간을 만든다. BuildKit 공식 쿠버네티스 예시와 같다) |
| `aws` | ECR 로그인, SBOM 올리기 | 사용자 1000, 읽기 전용, 권한 모두 뺌 |
| `trivy` | SBOM·취약점 목록 | 사용자 1000, 읽기 전용, 권한 모두 뺌 |

- 우선순위 `venfit-platform`, 업무 파드(`venfit.io/tier: business`)가 있는 노드를 피한다. 동시 빌드는 1개(`containerCap = 1`).
- 자원: buildkit 요청 0.5 CPU·1Gi(상한 2 CPU·3Gi). 큰 이미지(Spring Boot 등)가 3Gi를 넘으면 상한을 올린다.
- 캐시는 파드마다 비워진다(emptyDir). 빌드가 느리면 ECR 캐시(`--export-cache type=registry`)를 나중에 붙인다.

## Jenkinsfile 예시 (앱 레포에 둔다)

```groovy
pipeline {
  agent { label 'venfit-build' }
  environment {
    REGION   = 'ap-northeast-2'
    REGISTRY = '<계정 ID>.dkr.ecr.ap-northeast-2.amazonaws.com' // terraform output ecr_urls
    APP      = 'backend'                                         // backend, frontend, agent, mirror, erp-adapter, crawler
    SBOM_BUCKET = '<sbom 버킷>'                                  // terraform output s3_buckets["sbom"]
  }
  stages {
    stage('태그') {
      steps {
        script {
          // ECR 태그는 바꿀 수 없다(IMMUTABLE). 커밋마다 새 태그
          env.TAG = "${env.BUILD_NUMBER}-${env.GIT_COMMIT.take(7)}"
          env.IMAGE = "${env.REGISTRY}/venfit-customer-a/${env.APP}:${env.TAG}"
        }
      }
    }
    stage('ECR 로그인') {
      steps {
        container('aws') {
          sh '''
            pw=$(aws ecr get-login-password --region "$REGION")
            auth=$(printf 'AWS:%s' "$pw" | base64 | tr -d '\\n')
            printf '{"auths":{"%s":{"auth":"%s"}}}' "$REGISTRY" "$auth" > /docker-config/config.json
          '''
        }
      }
    }
    stage('빌드·푸시') {
      steps {
        container('buildkit') {
          sh '''
            buildctl build --frontend dockerfile.v0 \
              --local context=. --local dockerfile=. \
              --output type=image,name="$IMAGE",push=true
          '''
        }
      }
    }
    stage('SBOM·취약점') {
      steps {
        container('trivy') {
          sh '''
            trivy image --format cyclonedx --output sbom.cdx.json "$IMAGE"
            trivy image --severity HIGH,CRITICAL --exit-code 0 --format table --output vuln.txt "$IMAGE"
          '''
        }
        container('aws') {
          sh 'aws s3 cp sbom.cdx.json "s3://$SBOM_BUCKET/$APP/$TAG.cdx.json"'
        }
        archiveArtifacts artifacts: 'sbom.cdx.json,vuln.txt'
      }
    }
    // 다음: venfit-deploy의 이미지 태그 바꾸기(kustomize edit set image). GitHub 쓰기 자격 증명은 아직 정하지 않았다(확인 필요)
  }
}
```

- `Dockerfile`이 레포 맨 위가 아니면 `--local context=<폴더> --local dockerfile=<폴더>`로 바꾼다.
- 빌드 단계는 `RUN`마다 사용자 이름공간 안의 root(밖에서는 사용자 1000)로 돈다. 노드 권한은 없다.

## 확인

- 12/22 사전 점검 `30_verify` 5번 "BuildKit rootless 빌드·푸시": 같은 이미지·같은 보안 설정으로 노드(AL2023)에서 `RUN`이 있는 빌드를 ECR에 올린다(`precheck/manifests/build-push.yaml`).
- Jenkins 안에서 이 파드 틀이 뜨는지는 1/12 첫 Jenkinsfile에서 본다.

## 확인 필요

- 취약점 차단 기준(HIGH 이상이면 막을지)과 예외 승인자.
- venfit-deploy 태그 변경에 쓸 GitHub 자격 증명(배포 키 또는 GitHub 앱)과 그 보관 위치(Secrets Manager `cicd`?).
- 프론트엔드·중앙 레포에는 아직 Dockerfile이 없다(2026-12-18 기준. venfit-backend는 있음, venfit-mock-erp는 `mock_companies/`에만).

출처: https://github.com/moby/buildkit/blob/v0.35.2/docs/rootless.md, https://github.com/moby/buildkit/blob/v0.35.2/examples/kubernetes/job.rootless.yaml, Jenkins Helm 차트 jenkins-5.15.15 `values.yaml`(`additionalAgents`).
