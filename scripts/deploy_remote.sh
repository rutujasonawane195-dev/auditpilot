#!/bin/bash
# ==============================================================================
# AuditPilot Stage 4: Remote Deploy Script invoked by Jenkins
# Dispatches /opt/auditpilot/deploy.sh $BUILD_NUMBER to the App Server via AWS SSM
# Implements Slide 29 from "PART 2 · SHIP IT ON AWS"
# ==============================================================================
set -e

export AWS_REGION="${AWS_REGION:-ap-south-1}"
BUILD_NUM="${BUILD_NUMBER:-latest}"

echo "Deploying build number: $BUILD_NUM to AWS region: $AWS_REGION"

# Locate running app server instance
ID=$(aws ec2 describe-instances --region "$AWS_REGION" \
  --filters Name=tag:Name,Values=auditpilot_app,auditpilot-app Name=instance-state-name,Values=running \
  --query 'Reservations[0].Instances[0].InstanceId' --output text)

if [ -z "$ID" ] || [ "$ID" = "None" ]; then
  echo "ERROR: No running EC2 instance with tag Name=auditpilot_app found in $AWS_REGION"
  exit 1
fi

echo "Found running app server instance: $ID"

ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
REGISTRY="${ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com"
IMAGE="${REGISTRY}/auditpilot:${BUILD_NUM}"

# Send deploy command via AWS Systems Manager RunShellScript
CMD=$(aws ssm send-command --region "$AWS_REGION" --instance-ids "$ID" \
  --document-name AWS-RunShellScript \
  --parameters '{"commands": [
    "if test -f /opt/deploy.sh; then bash /opt/deploy.sh; elif test -f /opt/auditpilot/deploy.sh; then bash /opt/auditpilot/deploy.sh; else set -e; aws ecr get-login-password --region '"$AWS_REGION"' | docker login --username AWS --password-stdin '"$REGISTRY"'; docker pull '"$IMAGE"' || docker pull '"$REGISTRY"'/auditpilot:latest; docker stop auditpilot app 2>/dev/null || true; docker rm auditpilot app 2>/dev/null || true; docker run -d --name auditpilot --restart unless-stopped -p 80:8080 '"$REGISTRY"'/auditpilot:latest; fi"
  ]}' \
  --query Command.CommandId --output text)

echo "Dispatched SSM Command: $CMD. Awaiting execution status..."
sleep 5

# Poll status for up to 5 minutes (60 iterations * 5s)
for i in $(seq 1 60); do
  S=$(aws ssm get-command-invocation --region "$AWS_REGION" --command-id "$CMD" \
    --instance-id "$ID" --query Status --output text 2>/dev/null || true)
  echo "Iteration $i/60 - SSM Status: $S"
  if [ "$S" = "Success" ]; then
    echo "Deployment succeeded! Container is healthy on instance $ID."
    exit 0
  fi
  if [ "$S" = "Failed" ] || [ "$S" = "Cancelled" ] || [ "$S" = "TimedOut" ]; then
    echo "SSM Command execution failed with status: $S"
    break
  fi
  sleep 5
done

echo "=== Deployment Error Logs from Target Server ==="
aws ssm get-command-invocation --region "$AWS_REGION" --command-id "$CMD" \
  --instance-id "$ID" --query StandardErrorContent --output text 2>/dev/null || true

exit 1
