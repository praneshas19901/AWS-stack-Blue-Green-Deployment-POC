# Certificate for the ALB in the same region, or for CloudFront in us-east-1.
# Validation is DNS based and fully automated through Route 53.
resource "aws_acm_certificate" "this" {
  domain_name = var.domain_name

  subject_alternative_names = compact(concat(["*.${var.domain_name}"], var.subject_alternative_names))

  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }

  tags = { Name = var.certificate_tag }
}

resource "aws_route53_record" "validation" {
  for_each = {
    for dvo in aws_acm_certificate.this.domain_validation_options : dvo.domain_name => {
      name   = dvo.resource_record_name
      record = dvo.resource_record_value
      type   = dvo.resource_record_type
    }
  }

  zone_id         = var.hosted_zone_id
  name            = each.value.name
  type            = each.value.type
  records         = [each.value.record]
  ttl             = 60
  allow_overwrite = true
}

resource "aws_acm_certificate_validation" "this" {
  certificate_arn         = aws_acm_certificate.this.arn
  validation_record_fqdns = [for record in aws_route53_record.validation : record.fqdn]
}
