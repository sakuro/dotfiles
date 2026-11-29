# dot.2238.club - Dotfiles hosting proxy
#
# Rewrites:
#   /                            -> https://raw.githubusercontent.com/sakuro/dotfiles/refs/heads/main/bootstrap.sh
#   /.config/mise/config*.toml   -> the same path under the repository (allowlisted in the function)
#   anything else                -> 404

locals {
  zone_name = "2238.club"
  subdomain = "dot"
  domain    = "${local.subdomain}.${local.zone_name}"
  origin_id = "github-raw"
}

# The zone is created outside this configuration. Its records are also on Gandi LiveDNS until the nameservers
# are switched to Cloudflare.
data "cloudflare_zone" "main" {
  filter = {
    name = local.zone_name
  }
}

# -----------------------------------------------------------------------------
# ACM Certificate
# -----------------------------------------------------------------------------

resource "aws_acm_certificate" "dot" {
  provider          = aws.us_east_1
  domain_name       = local.domain
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}

resource "gandi_livedns_record" "validation" {
  for_each = {
    for dvo in aws_acm_certificate.dot.domain_validation_options : dvo.domain_name => {
      name  = dvo.resource_record_name
      type  = dvo.resource_record_type
      value = dvo.resource_record_value
    }
  }

  zone   = local.zone_name
  name   = trimsuffix(each.value.name, ".${local.zone_name}.")
  type   = each.value.type
  ttl    = 300
  values = [each.value.value]
}

resource "cloudflare_dns_record" "validation" {
  for_each = {
    for dvo in aws_acm_certificate.dot.domain_validation_options : dvo.domain_name => {
      name  = trimsuffix(dvo.resource_record_name, ".")
      type  = dvo.resource_record_type
      value = trimsuffix(dvo.resource_record_value, ".")
    }
  }

  zone_id = data.cloudflare_zone.main.id
  name    = each.value.name
  type    = each.value.type
  content = each.value.value
  ttl     = 300
  proxied = false
}

resource "aws_acm_certificate_validation" "dot" {
  provider        = aws.us_east_1
  certificate_arn = aws_acm_certificate.dot.arn

  validation_record_fqdns = concat(
    [for record in gandi_livedns_record.validation : "${record.name}.${local.zone_name}"],
    [for record in cloudflare_dns_record.validation : record.name],
  )
}

# -----------------------------------------------------------------------------
# CloudFront Function for URL rewriting
# -----------------------------------------------------------------------------

resource "aws_cloudfront_function" "rewrite" {
  name    = "dot-2238-club-rewrite"
  runtime = "cloudfront-js-2.0"
  publish = true
  code    = <<-EOF
    // Only the files that bootstrap.sh fetches through this site. Everything
    // else in the repository is not meant to be served from here.
    var allowed = [
      '/.config/mise/config.toml',
      '/.config/mise/config.linux.toml',
      '/.config/mise/config.macos.toml'
    ];

    function handler(event) {
      var request = event.request;
      var uri = request.uri;

      if (uri === '/' || uri === '') {
        request.uri = '/sakuro/dotfiles/refs/heads/main/bootstrap.sh';
      } else if (allowed.indexOf(uri) !== -1) {
        request.uri = '/sakuro/dotfiles/refs/heads/main' + uri;
      } else {
        return { statusCode: 404, statusDescription: 'Not Found' };
      }

      return request;
    }
  EOF
}

# -----------------------------------------------------------------------------
# CloudFront Distribution
# -----------------------------------------------------------------------------

# Caching is disabled so that a pushed fix is served immediately: this site
# distributes bootstrap.sh, which is piped to a shell.
data "aws_cloudfront_cache_policy" "caching_disabled" {
  name = "Managed-CachingDisabled"
}

data "aws_cloudfront_origin_request_policy" "cors_s3_origin" {
  name = "Managed-CORS-S3Origin"
}

resource "aws_cloudfront_distribution" "dot" {
  enabled         = true
  is_ipv6_enabled = true
  comment         = "dot.2238.club - Dotfiles proxy"
  aliases         = [local.domain]

  origin {
    domain_name = "raw.githubusercontent.com"
    origin_id   = local.origin_id

    custom_origin_config {
      http_port              = 80
      https_port             = 443
      origin_protocol_policy = "https-only"
      origin_ssl_protocols   = ["TLSv1.2"]
    }
  }

  default_cache_behavior {
    allowed_methods        = ["GET", "HEAD", "OPTIONS"]
    cached_methods         = ["GET", "HEAD"]
    target_origin_id       = local.origin_id
    viewer_protocol_policy = "https-only"
    compress               = true

    cache_policy_id          = data.aws_cloudfront_cache_policy.caching_disabled.id
    origin_request_policy_id = data.aws_cloudfront_origin_request_policy.cors_s3_origin.id

    function_association {
      event_type   = "viewer-request"
      function_arn = aws_cloudfront_function.rewrite.arn
    }
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    acm_certificate_arn      = aws_acm_certificate_validation.dot.certificate_arn
    ssl_support_method       = "sni-only"
    minimum_protocol_version = "TLSv1.2_2021"
  }
}

resource "gandi_livedns_record" "dot" {
  zone   = local.zone_name
  name   = local.subdomain
  type   = "CNAME"
  ttl    = 3600
  values = ["${aws_cloudfront_distribution.dot.domain_name}."]
}

resource "cloudflare_dns_record" "dot" {
  zone_id = data.cloudflare_zone.main.id
  name    = local.domain
  type    = "CNAME"
  content = aws_cloudfront_distribution.dot.domain_name
  ttl     = 3600
  # Proxying through Cloudflare would put a second CDN in front of CloudFront.
  proxied = false
}
