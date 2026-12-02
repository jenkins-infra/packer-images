local "common_goss_args" {
  expression = "--use-alpha=1 --loglevel DEBUG validate --max-concurrent=1 --retry-timeout 60s --sleep 60s --format documentation"
}

build {
  source "amazon-ebs.base" {
    name           = "windows"
    communicator   = "winrm"
    user_data_file = "./provisioning/setupWinRM.ps1"
    winrm_insecure = true
    winrm_timeout  = "20m"
    winrm_use_ssl  = true
    winrm_username = local.windows_winrm_user[var.image_type]

    fast_launch {
      enable_fast_launch = true
    }
  }
  source "azure-arm.base" {
    name         = "windows"
    communicator = "winrm"
    # List available offers and publishers with the command `az vm image list --publisher MicrosoftWindowsServer --all --output table`
    # Warnings: take quite some time
    image_offer     = "WindowsServer"
    image_publisher = "MicrosoftWindowsServer"
    # List available SKUs with the command `az vm image list-skus --offer WindowsServer --location eastus --publisher MicrosoftWindowsServer --output table`
    image_sku       = "${var.agent_os_version}-datacenter-core-g2"
    image_version   = try(local.images_versions["azure"]["windows"][var.agent_os_version][var.architecture], "N/A")
    os_type         = "Windows"
    os_disk_size_gb = local.disk_size_gb
    winrm_insecure  = true
    winrm_timeout   = "20m"
    winrm_use_ssl   = true
    winrm_username  = local.windows_winrm_user[var.image_type]
  }

  # Install OpenSSH before running Windows updates to ensure Open SSH server, client and libcrypto.dll are in sync
  # Ref. https://learn.microsoft.com/en-us/troubleshoot/windows-server/system-management-components/openssh-server-service-wont-start-error-1053
  provisioner "powershell" {
    pause_before      = "1m"
    environment_vars  = local.provisioning_env_vars
    elevated_user     = local.windows_winrm_user[var.image_type]
    elevated_password = build.Password
    inline = [
      "Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0",
      "Set-Service -Name sshd -StartupType 'Automatic'",
      "Start-Service sshd",
      "New-NetFirewallRule -Name sshd -DisplayName 'OpenSSH Server (sshd)' -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22 | Out-Null",
    ]
  }

  provisioner "windows-update" {
    only         = local.skip_on_pr ? ["skipped-on-pr"] : ["amazon-ebs.windows", "azure-arm.windows"]
    filters = [
      # exclude KB5007651:
      #   Update for Windows Security platform - KB5007651 (Version 10.0.29510.1001)
      # NB it can only be applied while the user is logged in.
      "exclude:$_.Title -like '*KB5007651*'",
      "include:$true",
    ]
    pause_before = "1m"
  }

  # Installing Docker requires a restart: this first call to the installation script will prepare requirements
  provisioner "powershell" {
    pause_before      = "1m"
    environment_vars  = local.provisioning_env_vars
    elevated_user     = local.windows_winrm_user[var.image_type]
    elevated_password = build.Password
    inline = [
      "Invoke-WebRequest -UseBasicParsing 'https://raw.githubusercontent.com/microsoft/Windows-Containers/Main/helpful_tools/Install-DockerCE/install-docker-ce.ps1' -o install-docker-ce.ps1",
      "install-docker-ce.ps1 -DockerVersion $env:DOCKER_VERSION -NoRestart -Verbose",
    ]
  }

  # Required for loading Windows Container Feature
  provisioner "windows-restart" {}

  # Install Docker-CE with Container feature loaded
  provisioner "powershell" {
    pause_before      = "1m"
    environment_vars  = local.provisioning_env_vars
    elevated_user     = local.windows_winrm_user[var.image_type]
    elevated_password = build.Password
    inline = [
      "Invoke-WebRequest -UseBasicParsing 'https://raw.githubusercontent.com/microsoft/Windows-Containers/Main/helpful_tools/Install-DockerCE/install-docker-ce.ps1' -o install-docker-ce.ps1",
      "install-docker-ce.ps1 -DockerVersion $env:DOCKER_VERSION -Verbose",
    ]
  }

  provisioner "file" {
    # Previous provisioner might restart
    pause_before = "1m"
    source       = "./provisioning/addSSHPubKey.ps1"
    destination  = "C:/"
  }

  provisioner "file" {
    source      = "./provisioning/visualstudio.vsconfig"
    destination = "C:/"
  }

  provisioner "file" {
    source      = "./gpg-keys"
    destination = "C:/"
  }

  provisioner "powershell" {
    environment_vars  = local.provisioning_env_vars
    elevated_user     = local.windows_winrm_user[var.image_type]
    elevated_password = build.Password
    script            = "./provisioning/windows-provision.ps1"
  }

  # Recommended (and sometimes required) before running deprovisioning (sysprep)
  # ref. https:#www.packer.io/docs/builders/azure/arm#windows
  # Note: skipped on pull requests
  provisioner "windows-restart" {
    # TODO: might be needed when reactivating Windows tests
    only        = local.skip_on_pr ? ["skipped-on-pr"] : ["amazon-ebs.windows", "azure-arm.windows"]
    max_retries = 3
    # Previous provisioner might restart
    pause_before = "1m"
  }

  provisioner "breakpoint" {
    note    = "Enable this breakpoint to pause before trying to run goss tests"
    disable = true
  }

  # Sanity check for PowerShell: ensure that pwsh is present
  provisioner "powershell" {
    inline = [
      "pwsh --version",
    ]
  }

  provisioner "shell-local" {
    inline_shebang = "/bin/bash -e"
    inline = [
      "\"$VENV/bin/python\" -m pip install --no-cache-dir \"pywinrm==${var.pywinrm_version}\"",
      "\"$VENV/bin/ansible-galaxy\" collection install -r tests/ansible/requirements.yml",
    ]
  }

  provisioner "powershell" {
    only   = ["azure-arm.windows"]
    script = "./provisioning/ConfigureRemotingForAnsible.ps1"
  }

  provisioner "ansible" {
    only                = ["azure-arm.windows"]
    playbook_file       = "tests/ansible/playbook-windows.yml"
    skip_version_check  = false
    user                = local.windows_winrm_user[var.image_type]
    use_proxy           = false
    extra_arguments = [
      "-e", "ansible_winrm_server_cert_validation=ignore",
      "-e", "ansible_winrm_transport=ntlm",
      "-e", "ansible_shell_type=cmd",
    ]
  }

  provisioner "ansible" {
    only            = ["amazon-ebs.windows"]
    playbook_file   = "tests/ansible/playbook-windows.yml"
    user            = "Administrator"
    use_proxy       = false
    extra_arguments = [
      "-e", "ansible_winrm_server_cert_validation=ignore",
      "-e", "ansible_winrm_transport=ntlm",
      "-e", "ansible_shell_type=cmd",
    ]
  }

  # This provisioner must be the last for Azure builds, after reboots
  # Note: skipped on pull requests
  provisioner "powershell" {
    only              = local.skip_on_pr ? ["skipped-on-pr"] : ["azure-arm.windows"]
    elevated_user     = local.windows_winrm_user[var.image_type]
    elevated_password = build.Password
    inline = [
      "& $env:SystemRoot\\System32\\Sysprep\\Sysprep.exe /oobe /generalize /quiet /quit /mode:vm",
      "while($true) { $imageState = Get-ItemProperty HKLM:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Setup\\State | Select ImageState; if($imageState.ImageState -ne 'IMAGE_STATE_GENERALIZE_RESEAL_TO_OOBE') { Write-Output $imageState.ImageState; Start-Sleep -s 10  } else { break } }"
    ]
  }

  # This provisioner must be the last for AWS EBS builds, after reboots
  # Note: skipped on pull requests
  provisioner "powershell" {
    only              = local.skip_on_pr ? ["skipped-on-pr"] : ["amazon-ebs.windows"]
    elevated_user     = local.windows_winrm_user[var.image_type]
    elevated_password = build.Password

    inline = [
      "& \"$env:ProgramFiles/amazon/ec2launch/ec2launch.exe\" sysprep",
    ]
  }
}
