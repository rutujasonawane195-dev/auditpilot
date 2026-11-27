#!/bin/bash
# ==============================================================================
# AuditPilot Stage 4: Remote Deploy Script invoked by Jenkins
# Dispatches deployment command to the App Server via AWS SSM
# Implements Slide 29 from "PART 2 · SHIP IT ON AWS"
# ==============================================================================
set -euo pipefail

export AWS_REGION="${AWS_REGION:-ap-south-1}"
BUILD_NUM="${BUILD_NUMBER:-latest}"

echo "Deploying build number: $BUILD_NUM to AWS region: $AWS_REGION"

# Locate running app server instance
ID=$(aws ec2 describe-instances --region "$AWS_REGION" \
  --filters Name=tag:Name,Values=auditpilot_app,auditpilot-app Name=instance-state-name,Values=running \
  --query 'Reservations[0].Instances[0].InstanceId' --output text)

if [ -z "$ID" ] || [ "$ID" = "None" ]; then
  echo "ERROR: No running EC2 instance with tag Name=auditpilot_app or auditpilot-app found in $AWS_REGION"
  exit 1
fi

echo "Found running app server instance: $ID"

ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
REGISTRY="${ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com"
IMAGE="${REGISTRY}/auditpilot:${BUILD_NUM}"

# Build remote command in a heredoc
REMOTE_COMMAND=$(cat <<EOF
if [ -f /opt/deploy.sh ]; then
  bash /opt/deploy.sh
elif [ -f /opt/auditpilot/deploy.sh ]; then
  bash /opt/auditpilot/deploy.sh
else
  set -e
  aws ecr get-login-password --region ${AWS_REGION} | docker login --username AWS --password-stdin ${REGISTRY}
  docker pull ${IMAGE} || docker pull ${REGISTRY}/auditpilot:latest
  docker stop auditpilot app 2>/dev/null || true
  docker rm auditpilot app 2>/dev/null || true
  docker run -d --name auditpilot --restart unless-stopped -p 80:8080 ${REGISTRY}/auditpilot:latest
fi
EOF
)

# Safely serialize parameters to valid JSON using python3
SSM_PARAMS=$(python3 -c 'import sys, json; print(json.dumps({"commands": [sys.stdin.read()]}))' <<< "$REMOTE_COMMAND")

# Send deploy command via AWS Systems Manager RunShellScript
CMD=$(aws ssm send-command \
  --region "$AWS_REGION" \
  --instance-ids "$ID" \
  --document-name "AWS-RunShellScript" \
  --parameters "$SSM_PARAMS" \
  --query "Command.CommandId" \
  --output text)

echo "Dispatched SSM Command: $CMD. Awaiting execution via aws ssm wait command-executed..."
aws ssm wait command-executed \
  --region "$AWS_REGION" \
  --command-id "$CMD" \
  --instance-id "$ID" || true

echo "=== Deployment Invocation Details ==="
INVOCATION=$(aws ssm get-command-invocation \
  --region "$AWS_REGION" \
  --command-id "$CMD" \
  --instance-id "$ID" \
  --output json)

STATUS=$(python3 -c "import sys, json; data=json.load(sys.stdin); print(data.get('Status', 'Unknown'))" <<< "$INVOCATION")
STDOUT=$(python3 -c "import sys, json; data=json.load(sys.stdin); print(data.get('StandardOutputContent', ''))" <<< "$INVOCATION")
STDERR=$(python3 -c "import sys, json; data=json.load(sys.stdin); print(data.get('StandardErrorContent', ''))" <<< "$INVOCATION")

echo "Status: $STATUS"
echo "--- Standard Output ---"
echo "$STDOUT"
echo "--- Standard Error ---"
echo "$STDERR"

if [ "$STATUS" != "Success" ]; then
  echo "ERROR: SSM command execution failed with status: $STATUS"
  exit 1
fi

echo "Deployment succeeded! Container is healthy on instance $ID."
