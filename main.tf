terraform {
  required_version = ">= 1.10.0"
}

resource "terraform_data" "demo" {
  input = "DevOps Made Easy"
}
