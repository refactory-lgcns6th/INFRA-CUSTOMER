# Bedrock 모델 구성 (클라우드 아키텍처 v2.0)
# - 기본 모델은 Claude Haiku 5.5. 판단이 어려운 단계에서만 상위 모델로 올린다(어느 단계에서 어떤 모델을 쓸지는 앱 설정 표).
# - 상위 모델은 특정하지 않고 bedrock_model_ids에 더해 허용한다. 모델을 바꿀 때 코드는 고치지 않는다.
# - 서울은 Haiku 5.5·Sonnet 5.5를 Global 교차 리전 추론으로만 부를 수 있다(요청이 해외 리전에서 처리될 수 있음).
#   국내 처리가 필요하면 bedrock_in_region_model_ids(서울 리전 안 모델)를 쓰고 bedrock_model_ids를 비운다.
# - 모델마다 애플리케이션 추론 프로필을 두어 Cost Explorer에서 따로 본다. 앱은 이 프로필 ARN을 modelId로 넘긴다.
#
# 확인 필요: AWS 문서에는 Global 프로필을 복사한 애플리케이션 추론 프로필을 부를 때 필요한 IAM 예시가 없다.
# 그래서 에이전트 역할에 프로필 ARN을 허용하고, 기반 모델 문장의 bedrock:InferenceProfileArn 조건에 프로필 ARN도 넣었다.
# 계정 연결 뒤 실제 호출로 확인하고, 필요 없는 허용은 줄인다.

locals {
  bedrock_actions = ["bedrock:InvokeModel", "bedrock:InvokeModelWithResponseStream"]

  # Global 시스템 추론 프로필 (이 리전 기준)
  bedrock_global_profiles = {
    for id in var.bedrock_model_ids :
    id => "arn:aws:bedrock:${var.region}:${local.account_id}:inference-profile/global.${id}"
  }

  # 애플리케이션 추론 프로필의 원본: Global 모델은 global 프로필, 서울 리전 안 모델은 기반 모델
  bedrock_app_profile_sources = var.enable_bedrock_app_profiles ? merge(
    local.bedrock_global_profiles,
    { for id in var.bedrock_in_region_model_ids : id => "arn:aws:bedrock:${var.region}::foundation-model/${id}" },
  ) : {}

  bedrock_app_profile_arns = [for p in aws_bedrock_inference_profile.app : p.arn]

  # 기반 모델 호출을 허용하는 프로필 조건: global 프로필 + 그것을 복사한 애플리케이션 프로필
  bedrock_global_profile_condition = concat(
    values(local.bedrock_global_profiles),
    [for id, p in aws_bedrock_inference_profile.app : p.arn if contains(var.bedrock_model_ids, id)],
  )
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
