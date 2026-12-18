# 이미지 빌드와 푸시 (Jenkins `venfit-build`·`venfit-push` 파드 틀)

앱 레포(BE·FE·AGENT·ERP 어댑터 등)의 Jenkinsfile이 코드를 검사하고 이미지를 빌드해 ECR에 올리고, SBOM과 다이제스트를 남기는 방법. 두 파드 틀은 이 레포 `eks_addons.tf`가 Jenkins Helm 설정(`additionalAgents`)으로 넣는다. 배포 계획서 12/18판 "Jenkins 파이프라인"을 따른다.

## 왜 파드를 둘로 나누나

쿠버네티스는 AWS 권한(IRSA)을 **파드 단위로만** 준다. 한 파드에서 검사·빌드·푸시를 다 하면 검사 도구(Trivy·Semgrep 등)도 푸시 권한을 같이 갖는다. 검사 도구가 공급망 공격으로 바뀌면 이미지를 바꿔치기해 올릴 수 있다. 그래서:

| 파드 | AWS 권한 | 하는 일 |
|---|---|---|
| `venfit-build` | **없음**(네임스페이스 기본 서비스 계정, 토큰도 안 붙임). 레지스트리 인증 파일도 없음 | 테스트, Semgrep, Trivy(비밀정보·IaC), 빌드(이미지 파일로만), 취약점 검사·SBOM, 차단 게이트 |
| `venfit-push` | 서비스 계정 `jenkins-push`(IRSA): 벤핏 앱 ECR 저장소 푸시·당기기, S3 `sbom` 쓰기뿐 | 게이트를 통과한 이미지 파일을 ECR에 올리고, 다이제스트를 받아 SBOM을 그 이름으로 보관 |
| 기본 에이전트 | 없음(토큰 안 붙임) | 다이제스트를 venfit-deploy에 기록(git) |

빌드 파드에서 푸시 파드로는 Jenkins `stash`/`unstash`로 이미지 파일(`image.tar`)과 SBOM만 넘긴다. 동시 에이전트가 1개(`containerCap = 1`)라 두 파드가 차례로 뜬다.

## 결정

| 항목 | 정한 것 | 이유 |
|---|---|---|
| 빌더 | **BuildKit rootless** `moby/buildkit:v0.35.2-rootless` | 특권(privileged)·Docker 소켓 없이 빌드한다. Kaniko(GoogleContainerTools/kaniko)는 2025-06에 보관(archived)되어 관리가 끝났다 |
| 빌드 결과 | 레지스트리가 아니라 이미지 파일(`--output type=docker,dest=image.tar`) | 빌드 파드에 푸시 권한이 없으므로 |
| 정적 분석 | `semgrep/semgrep:1.190.0`, 규칙 `p/default`, ERROR가 있으면 중단 | 배포 계획서 2단계 |
| 비밀정보·IaC | `aquasec/trivy:0.77.0`(CI와 같은 버전) `trivy fs --scanners secret,misconfig`, HIGH 이상이면 중단 | 배포 계획서 3단계 |
| 취약점·SBOM | 같은 Trivy로 이미지 파일(`--input image.tar`)을 검사. 수정판이 있는 HIGH·CRITICAL이면 중단(`--ignore-unfixed --exit-code 1`). SBOM은 CycloneDX | 배포 계획서 5·6단계. 클러스터 안 Trivy Operator는 SBOM을 만들지 않는다(venfit-deploy) |
| 푸시 | `quay.io/skopeo/stable:v1.25.1-immutable` `skopeo copy docker-archive:… docker://…` | 데몬 없이 이미지 파일을 올리고 다이제스트를 파일로 준다(`--digestfile`) |
| 배포 기준 | **다이제스트**(`@sha256:…`). 태그는 빌드마다 새로 붙이고 덮어쓸 수 없다(ECR IMMUTABLE) | 같은 이름에 다른 이미지가 올라가도 모르고 배포되는 일을 막는다 |
| 예외 | 앱 레포의 `.trivyignore.yaml`(취약점 ID, `statement`에 사유·승인자, `expired_at` 기한), Semgrep은 그 줄에 `# nosemgrep: <규칙> -- 사유`. 예외는 PR 리뷰로 승인 | 배포 계획서 "게이트 예외: 승인자·사유·기한" |

## 파드 구성

| 파드 | 컨테이너 | 보안 |
|---|---|---|
| 둘 다 | `jnlp`(Jenkins 연결, 차트 기본) | 차트 기본 |
| `venfit-build` | `buildkit`: `buildkitd`가 떠 있고 `buildctl`로 빌드 | 사용자 1000, 루트 파일 시스템 읽기 전용. **seccomp·AppArmor 풀림**, 권한 상승 막기 없음(rootlesskit이 사용자 이름공간을 만든다. BuildKit 공식 쿠버네티스 예시와 같다) |
| `venfit-build` | `trivy`, `semgrep`: `sleep`으로 대기, Jenkins가 명령을 넣는다 | 사용자 1000, 읽기 전용, 권한 모두 뺌. 쓰기는 `/tmp`(emptyDir) |
| `venfit-push` | `aws`(ECR 로그인 파일, S3 SBOM), `skopeo`(푸시) | 위와 같음 |

- 모두 우선순위 `venfit-platform`, 업무 파드(`venfit.io/tier: business`)가 있는 노드를 피한다.
- 자원: buildkit 요청 0.5 CPU·1Gi(상한 2 CPU·3Gi), semgrep 상한 1.5Gi. 큰 이미지(Spring Boot 등)가 넘치면 상한을 올린다.
- 캐시는 파드마다 비워진다(emptyDir). 빌드가 느리면 빌드 캐시를 나중에 붙인다(빌드 파드는 레지스트리 권한이 없으므로 레지스트리 캐시는 쓰지 않는다).
- Trivy 취약점 DB와 Semgrep 규칙은 빌드마다 NAT를 거쳐 받는다.

## Jenkinsfile 예시 (앱 레포에 둔다)

```groovy
pipeline {
  agent none
  options { skipDefaultCheckout() }
  environment {
    REGION      = 'ap-northeast-2'
    REGISTRY    = '<계정 ID>.dkr.ecr.ap-northeast-2.amazonaws.com' // terraform output ecr_urls
    APP         = 'backend'                                         // backend, frontend, agent, mirror, erp-adapter, crawler
    SBOM_BUCKET = '<sbom 버킷>'                                     // terraform output s3_buckets["sbom"]
  }
  stages {
    stage('검사·빌드') {
      agent { label 'venfit-build' }   // AWS 권한 없음
      steps {
        checkout scm
        script {
          env.TAG   = "${env.BUILD_NUMBER}-${env.GIT_COMMIT.take(7)}"   // ECR 태그는 덮어쓸 수 없다. 빌드마다 새 태그
          env.IMAGE = "${env.REGISTRY}/venfit-customer-a/${env.APP}:${env.TAG}"
        }
        // 1. 테스트: 앱마다 다름(예: ./gradlew test). 필요한 도구 컨테이너는 앱 레포에서 정한다
        container('semgrep') {          // 2. 정적 분석: ERROR가 있으면 중단
          sh 'semgrep scan --config p/default --error --severity ERROR --metrics=off'
        }
        container('trivy') {            // 3. 비밀정보·IaC: HIGH 이상이면 중단
          sh 'trivy fs --scanners secret,misconfig --severity HIGH,CRITICAL --exit-code 1 .'
        }
        container('buildkit') {         // 4. 빌드: 이미지 파일로만
          sh '''
            buildctl build --frontend dockerfile.v0 \
              --local context=. --local dockerfile=. \
              --output type=docker,name="$IMAGE",dest=image.tar
          '''
        }
        container('trivy') {            // 5. SBOM, 6. 게이트: 수정판이 있는 HIGH·CRITICAL이면 중단
          sh '''
            ignore=""; [ -f .trivyignore.yaml ] && ignore="--ignorefile .trivyignore.yaml"
            trivy image --input image.tar --format cyclonedx --output sbom.cdx.json
            trivy image --input image.tar $ignore --severity HIGH,CRITICAL --ignore-unfixed --exit-code 1
          '''
        }
        stash name: 'image', includes: 'image.tar,sbom.cdx.json'
        archiveArtifacts artifacts: 'sbom.cdx.json'
      }
    }
    stage('푸시') {
      agent { label 'venfit-push' }    // 이 파드만 IRSA jenkins-push
      steps {
        unstash 'image'
        container('aws') {
          sh '''
            pw=$(aws ecr get-login-password --region "$REGION")
            auth=$(printf 'AWS:%s' "$pw" | base64 | tr -d '\\n')
            printf '{"auths":{"%s":{"auth":"%s"}}}' "$REGISTRY" "$auth" > /docker-config/config.json
          '''
        }
        container('skopeo') {           // 7. 게이트를 통과한 이미지 파일만 올리고 다이제스트를 받는다
          sh 'skopeo copy --authfile /docker-config/config.json --digestfile digest.txt docker-archive:image.tar "docker://$IMAGE"'
        }
        script { env.DIGEST = readFile('digest.txt').trim() }   // sha256:...
        container('aws') {              // SBOM은 다이제스트 이름으로 보관(주 1회 재검사가 읽는다)
          sh 'aws s3 cp sbom.cdx.json "s3://$SBOM_BUCKET/$APP/${DIGEST#sha256:}.cdx.json"'
        }
        stash name: 'digest', includes: 'digest.txt'
        archiveArtifacts artifacts: 'digest.txt'
      }
    }
    stage('배포 기록') {
      agent any                         // 기본 에이전트(AWS 권한 없음)
      steps {
        unstash 'digest'
        // venfit-deploy의 apps/<앱>/kustomization.yaml에서 images[].digest를 바꿔 커밋한다. Argo CD가 그 다이제스트로 배포한다.
        // GitHub 쓰기 자격 증명은 아직 정하지 않았다(확인 필요). 정해지면 withCredentials로 감싼다.
        sh '''
          git clone --depth 1 https://github.com/refactory-lgcns6th/venfit-deploy.git deploy
          d=$(cat digest.txt)
          sed -i "s/^\\(    digest: \\).*/\\1\\"$d\\"/" "deploy/apps/$APP/kustomization.yaml"
          git -C deploy diff
        '''
      }
    }
  }
}
```

- `Dockerfile`이 레포 맨 위가 아니면 `--local context=<폴더> --local dockerfile=<폴더>`로 바꾼다.
- 빌드 단계는 `RUN`마다 사용자 이름공간 안의 root(밖에서는 사용자 1000)로 돈다. 노드 권한은 없다.
- 빌드 파드는 레지스트리 인증이 없으므로 `FROM` 베이스 이미지는 공개 이미지(Docker Hub 공식, `public.ecr.aws`)만 쓴다.
- `stash`한 이미지 파일은 Jenkins 컨트롤러 볼륨(`gp3-ci`)을 거친다. 이미지가 크면(1GB 이상) 볼륨 크기를 본다.

예외 파일 예시(앱 레포 `.trivyignore.yaml`):

```yaml
vulnerabilities:
  - id: CVE-0000-00000
    statement: "수정판 없음, 쓰지 않는 기능. 승인: <승인자>, PR #00"
    expired_at: 2027-01-22
```

## 확인

- 12/22 사전 점검 `30_verify` 5번:
  - "BuildKit rootless 빌드(권한 없음)": 같은 이미지·같은 보안 설정, 서비스 계정 토큰 없이 노드(AL2023)에서 `RUN`이 있는 빌드를 이미지 파일로 만든다(`precheck/manifests/build.yaml`).
  - "ECR 푸시(jenkins-push IRSA)": 푸시 권한을 확인한다(`precheck/manifests/ecr-push.yaml`).
- Jenkins 안에서 두 파드 틀이 뜨고 `stash`로 넘어가는지는 1/12 첫 Jenkinsfile에서 본다.

## 확인 필요

- 게이트 예외 승인자(누가 `.trivyignore.yaml`·`nosemgrep` PR을 승인하나).
- venfit-deploy에 다이제스트를 쓸 GitHub 자격 증명(배포 키 또는 GitHub 앱)과 그 보관 위치(Secrets Manager `cicd`?). 그 전까지는 사람이 `digest.txt`를 보고 venfit-deploy PR을 연다.
- 프론트엔드·중앙 레포에는 아직 Dockerfile이 없다(2026-12-18 기준. venfit-backend는 있음, venfit-mock-erp는 `mock_companies/`에만).

출처: https://github.com/moby/buildkit/blob/v0.35.2/docs/rootless.md, https://github.com/moby/buildkit/blob/v0.35.2/examples/kubernetes/job.rootless.yaml, https://github.com/semgrep/semgrep/releases/tag/v1.190.0, https://quay.io/repository/skopeo/stable, https://github.com/containers/skopeo/blob/main/docs/skopeo-copy.1.md(`--digestfile`), https://trivy.dev/latest/docs/configuration/filtering/(`.trivyignore.yaml`), Jenkins Helm 차트 jenkins-5.15.15 `values.yaml`(`additionalAgents`)·`templates/_helpers.tpl`(에이전트 서비스 계정).
