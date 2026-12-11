terraform {
  backend "s3" {
    bucket       = "ci-rassul-kadyrov-6720-tfstate-774666651474"
    key          = "prod/terraform.tfstate"
    region       = "ap-southeast-2"
    encrypt      = true
    use_lockfile = true
  }
}
