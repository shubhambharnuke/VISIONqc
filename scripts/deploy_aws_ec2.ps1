# VisionQC AWS EC2 Automated Deployment Script
# Prerequisites:
#   1. AWS CLI v2 installed (`aws --version`)
#   2. AWS credentials configured (`aws configure`)

param(
    [string]$InstanceType = "t3.medium",
    [string]$KeyName = "visionqc-ec2-key",
    [string]$SecurityGroupName = "visionqc-sg",
    [int]$VolumeSizeGB = 30
)

$ErrorActionPreference = "Stop"

Write-Host "=== 1. Verifying AWS CLI & Identity ===" -ForegroundColor Cyan
$identity = aws sts get-caller-identity --output json | ConvertFrom-Json
$region = aws configure get region
if (-not $region) { $region = "us-east-1" }
Write-Host "AWS Account: $($identity.Account) | Region: $region" -ForegroundColor Green

# 2. Create SSH Key Pair if needed
$sshDir = "$env:USERPROFILE\.ssh"
if (-not (Test-Path $sshDir)) { New-Item -ItemType Directory -Path $sshDir | Out-Null }
$keyPath = "$sshDir\$KeyName.pem"

$existingKey = aws ec2 describe-key-pairs --key-names $KeyName --region $region 2>$null
if (-not $existingKey) {
    Write-Host "=== 2. Creating EC2 Key Pair '$KeyName' ===" -ForegroundColor Cyan
    $keyMaterial = aws ec2 create-key-pair --key-name $KeyName --region $region --query 'KeyMaterial' --output text
    Set-Content -Path $keyPath -Value $keyMaterial -Encoding ascii
    icacls $keyPath /inheritance:r /grant:r "$($env:USERNAME):R" | Out-Null
    Write-Host "Saved private key to $keyPath" -ForegroundColor Green
} else {
    Write-Host "Using existing Key Pair '$KeyName' (expecting $keyPath)" -ForegroundColor Yellow
}

# 3. Create Security Group
Write-Host "=== 3. Configuring Security Group '$SecurityGroupName' ===" -ForegroundColor Cyan
$vpcId = aws ec2 describe-vpcs --filters "Name=is-default,Values=true" --region $region --query "Vpcs[0].VpcId" --output text
$sgId = aws ec2 describe-security-groups --filters "Name=group-name,Values=$SecurityGroupName" "Name=vpc-id,Values=$vpcId" --region $region --query "SecurityGroups[0].GroupId" --output text

if (-not $sgId -or $sgId -eq "None") {
    $sgId = aws ec2 create-security-group --group-name $SecurityGroupName --description "VisionQC MLOps Stack" --vpc-id $vpcId --region $region --query "GroupId" --output text
    foreach ($port in @(22, 3000, 8000, 9090, 3001)) {
        aws ec2 authorize-security-group-ingress --group-id $sgId --protocol tcp --port $port --cidr 0.0.0.0/0 --region $region | Out-Null
    }
    Write-Host "Created Security Group $sgId with ports 22, 3000, 8000, 9090, 3001 open" -ForegroundColor Green
} else {
    Write-Host "Using existing Security Group $sgId" -ForegroundColor Yellow
}

# 4. Find latest Ubuntu 24.04 LTS AMI
Write-Host "=== 4. Finding Ubuntu 24.04 LTS AMI in $region ===" -ForegroundColor Cyan
$amiId = aws ssm get-parameters --names /aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id --region $region --query "Parameters[0].Value" --output text
Write-Host "Using AMI: $amiId" -ForegroundColor Green

# 5. Launch EC2 Instance
Write-Host "=== 5. Launching EC2 Instance ($InstanceType) ===" -ForegroundColor Cyan
$blockMapping = "[{`"DeviceName`":`"/dev/sda1`",`"Ebs`":{`"VolumeSize`":$VolumeSizeGB,`"VolumeType`":`"gp3`"}}]"
$instanceId = aws ec2 run-instances `
    --image-id $amiId `
    --count 1 `
    --instance-type $InstanceType `
    --key-name $KeyName `
    --security-group-ids $sgId `
    --block-device-mappings $blockMapping `
    --user-data file://scripts/ec2_userdata.sh `
    --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=VisionQC-Server}]" `
    --region $region `
    --query "Instances[0].InstanceId" `
    --output text

Write-Host "Launched Instance: $instanceId. Waiting for running state..." -ForegroundColor Yellow
aws ec2 wait instance-running --instance-ids $instanceId --region $region

$publicIp = aws ec2 describe-instances --instance-ids $instanceId --region $region --query "Reservations[0].Instances[0].PublicIpAddress" --output text
Write-Host "Instance is running at Public IP: $publicIp" -ForegroundColor Green

# 6. Wait for SSH & bootstrap completion
Write-Host "=== 6. Waiting for Docker & repo bootstrap on EC2 (may take 1-2 mins) ===" -ForegroundColor Cyan
$sshOpts = @("-i", $keyPath, "-o", "StrictHostKeyChecking=no", "-o", "ConnectTimeout=10")
for ($i = 0; $i -lt 30; $i++) {
    $ready = ssh @sshOpts ubuntu@$publicIp "test -f /tmp/visionqc-bootstrap-done && echo READY" 2>$null
    if ($ready -eq "READY") { break }
    Start-Sleep -Seconds 10
    Write-Host "." -NoNewline
}
Write-Host ""

# 7. Upload trained model weights
$modelFile = "ml/models/saved/efficientnet_b0_candidate.pth"
if (Test-Path $modelFile) {
    Write-Host "=== 7. Uploading trained EfficientNet-B0 checkpoint ===" -ForegroundColor Cyan
    ssh @sshOpts ubuntu@$publicIp "mkdir -p /home/ubuntu/visionqc/ml/models/saved"
    scp @sshOpts $modelFile "ubuntu@${publicIp}:/home/ubuntu/visionqc/ml/models/saved/"
}

# 8. Configure environment and start Docker Compose
Write-Host "=== 8. Building and starting VisionQC Docker Compose stack ===" -ForegroundColor Cyan
$corsJson = "[`"`"http://${publicIp}:3000`"`",`"`"http://localhost:3000`"`"]"
$remoteCmd = @"
cd /home/ubuntu/visionqc
cat << 'EOF' > .env
NEXT_PUBLIC_API_URL=http://${publicIp}:8000
BACKEND_CORS_ORIGINS=["http://${publicIp}:3000","http://localhost:3000"]
EOF
docker compose up -d --build
"@
ssh @sshOpts ubuntu@$publicIp $remoteCmd

Write-Host ""
Write-Host "=== VisionQC Deployed on AWS EC2! ===" -ForegroundColor Green
Write-Host "Instance ID : $instanceId (Region: $region)"
Write-Host "Frontend UI : http://${publicIp}:3000"
Write-Host "Backend API : http://${publicIp}:8000/docs"
Write-Host "Prometheus  : http://${publicIp}:9090"
Write-Host "Grafana     : http://${publicIp}:3001 (admin / admin)"
Write-Host ""
Write-Host "To terminate and stop billing when done:" -ForegroundColor Yellow
Write-Host "aws ec2 terminate-instances --instance-ids $instanceId --region $region"
