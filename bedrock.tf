# Bedrock 모델 구성 (클라우드 아키텍처 v2.4, 작업 지시 v6)
# - 기본 모델은 Claude Haiku 5.5. 판단이 어려운 단계에서만 상위 모델로 올린다(어느 단계에서 어떤 모델을 쓸지는 앱 설정 표).
# - 허용 목록 = bedrock_model_ids + bedrock_fallback_model_ids(장애 대체 모델, SYS-10). 목록 밖 모델은 IAM이 거부한다.
# - 처리 방식(bedrock_inference_mode, SYS-12)
#     global   : Global 교차 리전 추론 프로필(global.<ID>)로 부른다. 요청이 해외 리전에서 처리될 수 있다.
#     regional : 서울 리전 안 기반 모델만 부른다(국내 처리). 서울 리전 안 호출을 지원하는 모델만 넣는다(README).
# - 모델마다 애플리케이션 추론 프로필을 두어 Cost Explorer에서 따로 본다. 앱은 이 프로필 ARN을 modelId로 넘긴다.
#
# 확인 필요: AWS 문서에는 Global 프로필을 복사한 애플리케이션 추론 프로필을 부를 때 필요한 IAM 예시가 없다.
# 그래서 에이전트 역할에 프로필 ARN을 허용하고, 기반 모델 문장의 bedrock:InferenceProfileArn 조건에 프로필 ARN도 넣었다.
# 계정 연결 뒤 실제 호출로 확인하고(사전 점검 30_verify.sh), 필요 없는 허용은 줄인다.

locals {
  bedrock_actions = ["bedrock:InvokeModel", "bedrock:InvokeModelWithResponseStream"]
  bedrock_global  = var.bedrock_inference_mode == "global"

  # 허용 목록: 기본·상위 모델 + 장애 대체 모델
  bedrock_allowed_ids = distinct(concat(var.bedrock_model_ids, var.bedrock_fallback_model_ids))

  # Global 시스템 추론 프로필 (이 리전 기준). regional이면 비어 있다
  bedrock_global_profiles = local.bedrock_global ? {
    for id in local.bedrock_allowed_ids :
    id => "arn:aws:bedrock:${var.region}:${local.account_id}:inference-profile/global.${id}"
  } : {}

  # 서울 리전 안 기반 모델. global이면 비어 있다
  bedrock_regional_models = local.bedrock_global ? {} : {
    for id in local.bedrock_allowed_ids :
    id => "arn:aws:bedrock:${var.region}::foundation-model/${id}"
  }

  # 애플리케이션 추론 프로필의 원본: global이면 global 프로필, regional이면 서울 리전 기반 모델
  bedrock_app_profile_sources = var.enable_bedrock_app_profiles ? merge(local.bedrock_global_profiles, local.bedrock_regional_models) : {}

  bedrock_app_profile_arns = [for p in aws_bedrock_inference_profile.app : p.arn]

  # 기반 모델 호출을 허용하는 프로필 조건(global): global 프로필 + 그것을 복사한 애플리케이션 프로필
  bedrock_global_profile_condition = local.bedrock_global ? concat(
    values(local.bedrock_global_profiles),
    local.bedrock_app_profile_arns,
  ) : []
}

resource "aws_bedrock_inference_profile" "app" {
  for_each    = local.bedrock_app_profile_sources
  name        = "${local.name}-${replace(replace(each.key, "anthropic.", ""), ".", "-")}"
  description = "VenFit agent: ${each.key}"

  model_source {
    copy_from = each.value
  }

  tags = { Component = "bedrock", Model = each.key }
}
