# This source defines all the common settings for any AWS AMI (whatever Operating System)
source "amazon-ebs" "base" {
  skip_create_ami = var.build_type == "dev" ? true : false # skip ami creation on PRs and local dev
  ami_name        = "${local.image_name}-${var.image_version}-${local.now_unix_timestamp}"

  # Note: either instance_type or spot_instance_types must be specified
  instance_type       = var.aws_use_spot ? "" : local.aws_spot_instance_types[var.architecture][0]
  spot_instance_types = var.aws_use_spot ? local.aws_spot_instance_types[var.architecture] : []
  spot_price          = var.aws_use_spot ? "auto" : ""

  # Egg-and-chicken: what is the base image to start from (eg. what is my egg)?
  # Note: tracked by updatecli
  source_ami = try(local.images_versions["aws"][var.agent_os_type][var.agent_os_version][var.architecture], "N/A")

  # Define custom rootfs for build to avoid later filesystem extension during agent startups
  launch_block_device_mappings {
    delete_on_termination = true
    device_name           = "/dev/sda1"
    volume_size           = 50
    volume_type           = "gp3"
  }

  # Enforce IMDS v2 as per https://aws.amazon.com/blogs/security/get-the-full-benefits-of-imdsv2-and-disable-imdsv1-across-your-aws-infrastructure/
  imds_support = "v2.0"
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1 # Do not allow access to IMDS through NAT-ed containers
    instance_metadata_tags      = "disabled"
  }

  # Where to export the AMI
  ami_regions = [
    var.aws_destination_region
  ]

  # To improve audit and garbage collecting, we provide tags
  tags = {
    Name          = "${local.image_name}-Packer-${var.architecture}"
    imageplatform = var.architecture
    imagetype     = local.image_name
    timestamp     = local.now_unix_timestamp
    version       = var.image_version
    scm_ref       = var.scm_ref
    build_type    = var.build_type
  }
}

# This source defines all the common settings for any Azure image (whatever Operating System)
source "azure-arm" "base" {
  skip_create_image = var.build_type == "dev" ? true : false # skip image creation on PRs and local development
  vm_size           = local.azure_vm_size[var.architecture]

  # network defined in https://github.com/jenkins-infra/azure-net
  virtual_network_name                = "infra-ci-jenkins-io-sponsored-vnet"
  virtual_network_subnet_name         = "infra-ci-jenkins-io-sponsored-vnet-packer-builds"
  virtual_network_resource_group_name = "infra-ci-jenkins-io-sponsored"

  # Resource group where to create the VM resources (required to scope permissions into this resource group)
  build_resource_group_name = "${var.build_type}-packer-builds"

  # Azure API connection
  client_id       = var.azure_client_id
  client_secret   = var.azure_client_secret
  subscription_id = var.azure_subscription_id

  # Where to export the image
  shared_image_gallery_destination {
    subscription   = var.azure_gallery_subscription_id
    resource_group = "${var.build_type}-packer-images"
    gallery_name   = "${var.build_type}_packer_images"
    # Not unique name defined in https://github.com/jenkins-infra/azure
    image_name          = "${local.image_name}"
    image_version       = var.image_version
    replication_regions = lookup(local.azure_galleries, "${var.build_type}_packer_images", [])
  }

  # To improve audit and garbage collecting, we provide tags
  azure_tags = {
    imageplatform = var.architecture
    timestamp     = local.now_unix_timestamp
    version       = var.image_version
    scm_ref       = var.scm_ref
    build_type    = var.build_type
  }
}

# This source defines all the common settings for any Azure image (whatever Operating System)
source "docker" "base" {
  image = try("${var.agent_os_type}@${local.images_versions["docker"]["ubuntu"][var.agent_os_version][var.architecture]}", "N/A")

  # Persist image on local docker engine
  commit = true

  # To improve audit and garbage collecting, we provide "labels" to the image
  changes = [
    "LABEL timestamp     = ${local.now_unix_timestamp}",
    "LABEL version       = ${var.image_version}",
    "LABEL scm_ref       = ${var.scm_ref}",
    "LABEL build_type    = ${var.build_type}",
    "ENV LANG=${var.locale}",
    "ENV LANGUAGE=${element(split(".", var.locale), 0)}:${element(split("_", var.locale), 0)}",
    "ENV LC_ALL=${var.locale}",
    "ENV AGENT_WORKDIR=/home/jenkins/agent",
    "ENV PATH=/opt/nodejs/bin:/usr/local/go/bin:/home/jenkins/.asdf/shims:/home/jenkins/.asdf/bin:$${PATH}",
    "WORKDIR /home/jenkins",
    "ENTRYPOINT [\"/usr/local/bin/jenkins-agent\"]",
    "USER jenkins",
  ]
}

# This source is used to run tests against an already built image
source "docker" "test" {
  image = "jenkinsciinfra/jenkins-agent-ubuntu-22.04"

  # Don't persist image on local docker engine
  commit  = false
  discard = true

  # Run as root so ansible's `become: true` and `become_user: jenkins` can sudo without requiring jenkins in sudoers
  run_command = ["-d", "-i", "-t", "-u", "root", "--entrypoint=/bin/sh", "--", "{{.Image}}"]
}
