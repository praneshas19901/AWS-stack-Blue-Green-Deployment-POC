locals {
  managed_rules = [
    { name = "common-rule-set", priority = 1, rule = "AWSManagedRulesCommonRuleSet" },
    { name = "known-bad-inputs", priority = 2, rule = "AWSManagedRulesKnownBadInputsRuleSet" },
    { name = "sql-injection", priority = 3, rule = "AWSManagedRulesSQLiRuleSet" },
    { name = "ip-reputation", priority = 4, rule = "AWSManagedRulesAmazonIpReputationList" },
  ]
}

data "aws_cloudfront_cache_policy" "optimized" {
  name = "Managed-CachingOptimized"
}

data "aws_cloudfront_cache_policy" "disabled" {
  name = "Managed-CachingDisabled"
}

data "aws_cloudfront_origin_request_policy" "all_viewer" {
  name = "Managed-AllViewer"
}

# WAF for CloudFront must be created in us-east-1 with scope CLOUDFRONT.
resource "aws_wafv2_web_acl" "this" {
  name        = "${var.name}-cloudfront-waf"
  description = "Edge rule set for ${var.domain_name}"
  scope       = "CLOUDFRONT"

  default_action {
    allow {}
  }

  dynamic "rule" {
    for_each = local.managed_rules

    content {
      name     = rule.value.name
      priority = rule.value.priority

      override_action {
        none {}
      }

      statement {
        managed_rule_group_statement {
          name        = rule.value.rule
          vendor_name = "AWS"
        }
      }

      visibility_config {
        cloudwatch_metrics_enabled = true
        metric_name                = rule.value.name
        sampled_requests_enabled   = true
      }
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "${var.name}-cloudfront-waf"
    sampled_requests_enabled   = true
  }

  tags = { Name = "${var.name}-cloudfront-waf" }
}

resource "aws_cloudfront_origin_access_control" "error_page" {
  name                              = "${var.name}-error-page"
  description                       = "CloudFront access to the S3 error page"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

resource "aws_cloudfront_distribution" "this" {
  enabled             = true
  is_ipv6_enabled     = true
  comment             = "${var.name} website"
  default_root_object = "index.html"
  price_class         = "PriceClass_All"
  http_version        = "http2and3"
  web_acl_id          = aws_wafv2_web_acl.this.arn

  aliases = [var.domain_name]

  origin {
    origin_id   = "primary"
    domain_name = var.primary_origin_domain

    custom_origin_config {
      http_port              = 80
      https_port             = 443
      origin_protocol_policy = "https-only"
      origin_ssl_protocols   = ["TLSv1.2"]
    }
  }

  origin {
    origin_id   = "secondary"
    domain_name = var.secondary_origin_domain

    custom_origin_config {
      http_port              = 80
      https_port             = 443
      origin_protocol_policy = "https-only"
      origin_ssl_protocols   = ["TLSv1.2"]
    }
  }

  # DNS name that fails over by itself. Used for the paths that accept writes.
  origin {
    origin_id   = "active"
    domain_name = var.active_origin_domain

    custom_origin_config {
      http_port              = 80
      https_port             = 443
      origin_protocol_policy = "https-only"
      origin_ssl_protocols   = ["TLSv1.2"]
    }
  }

  # The error page is in S3, so it works when no region can answer.
  origin {
    origin_id                = "error-page"
    domain_name              = var.error_page_domain
    origin_access_control_id = aws_cloudfront_origin_access_control.error_page.id
  }

  # If the primary region fails, CloudFront sends the request to region 2.
  origin_group {
    origin_id = "regional-failover"

    failover_criteria {
      status_codes = [500, 502, 503, 504]
    }

    member {
      origin_id = "primary"
    }

    member {
      origin_id = "secondary"
    }
  }

  default_cache_behavior {
    target_origin_id       = "regional-failover"
    viewer_protocol_policy = "redirect-to-https"
    allowed_methods        = ["GET", "HEAD", "OPTIONS"] # the limit of an origin group
    cached_methods         = ["GET", "HEAD", "OPTIONS"]
    compress               = true

    cache_policy_id          = data.aws_cloudfront_cache_policy.optimized.id
    origin_request_policy_id = data.aws_cloudfront_origin_request_policy.all_viewer.id
  }

  # The API accepts every method and is never cached at the edge.
  ordered_cache_behavior {
    path_pattern           = "/api/*"
    target_origin_id       = "active"
    viewer_protocol_policy = "redirect-to-https"
    allowed_methods        = ["DELETE", "GET", "HEAD", "OPTIONS", "PATCH", "POST", "PUT"]
    cached_methods         = ["GET", "HEAD"]
    compress               = true

    cache_policy_id          = data.aws_cloudfront_cache_policy.disabled.id
    origin_request_policy_id = data.aws_cloudfront_origin_request_policy.all_viewer.id
  }

  ordered_cache_behavior {
    path_pattern           = var.error_page_path
    target_origin_id       = "error-page"
    viewer_protocol_policy = "redirect-to-https"
    allowed_methods        = ["GET", "HEAD"]
    cached_methods         = ["GET", "HEAD"]
    compress               = true

    cache_policy_id = data.aws_cloudfront_cache_policy.optimized.id
  }

  # A status that the app does not send (for example a WAF block or an origin
  # failure) still shows the custom error page. 404 stays as it is, and
  # CloudFront has no error response for 401.
  dynamic "custom_error_response" {
    for_each = [400, 403, 405, 414, 416, 500, 501, 502, 503, 504]

    content {
      error_code            = custom_error_response.value
      response_code         = custom_error_response.value
      response_page_path    = var.error_page_path
      error_caching_min_ttl = 0
    }
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    acm_certificate_arn      = var.certificate_arn
    ssl_support_method       = "sni-only"
    minimum_protocol_version = "TLSv1.2_2021"
  }

  tags = { Name = "${var.name}-cdn" }
}
