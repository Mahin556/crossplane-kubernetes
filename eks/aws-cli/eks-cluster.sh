#!/usr/bin/env bash
set -euo pipefail

ACTION="${1:-create}"
CLUSTER_NAME="${EKS_CLUSTER_NAME:-floci-eks}"
REGION="${AWS_DEFAULT_REGION:-us-east-1}"
K8S_VERSION="${EKS_K8S_VERSION:-1.31}"

CLUSTER_ROLE="${CLUSTER_NAME}-cluster-role"
NODE_ROLE="${CLUSTER_NAME}-node-role"
NODEGROUP="${CLUSTER_NAME}-ng"
VPC_NAME="${CLUSTER_NAME}-vpc"

if [ "$ACTION" = "create" ]; then
  echo "Creating VPC and Subnets..."
  VPC_ID=$(aws ec2 create-vpc --cidr-block 10.20.0.0/16 \
    --tag-specifications "ResourceType=vpc,Tags=[{Key=Name,Value=${VPC_NAME}}]" \
    --query 'Vpc.VpcId' --output text)
  aws ec2 modify-vpc-attribute --vpc-id "$VPC_ID" --enable-dns-support '{"Value":true}'
  aws ec2 modify-vpc-attribute --vpc-id "$VPC_ID" --enable-dns-hostnames '{"Value":true}'

  IGW_ID=$(aws ec2 create-internet-gateway --query 'InternetGateway.InternetGatewayId' --output text)
  aws ec2 attach-internet-gateway --internet-gateway-id "$IGW_ID" --vpc-id "$VPC_ID"

  SUBNET_1=$(aws ec2 create-subnet --vpc-id "$VPC_ID" --availability-zone "${REGION}a" --cidr-block 10.20.1.0/24 --query 'Subnet.SubnetId' --output text)
  SUBNET_2=$(aws ec2 create-subnet --vpc-id "$VPC_ID" --availability-zone "${REGION}b" --cidr-block 10.20.2.0/24 --query 'Subnet.SubnetId' --output text)

  RT_ID=$(aws ec2 create-route-table --vpc-id "$VPC_ID" --query 'RouteTable.RouteTableId' --output text)
  aws ec2 create-route --route-table-id "$RT_ID" --destination-cidr-block 0.0.0.0/0 --gateway-id "$IGW_ID" >/dev/null
  aws ec2 associate-route-table --route-table-id "$RT_ID" --subnet-id "$SUBNET_1" >/dev/null
  aws ec2 associate-route-table --route-table-id "$RT_ID" --subnet-id "$SUBNET_2" >/dev/null

  SG_ID=$(aws ec2 create-security-group --group-name "${CLUSTER_NAME}-sg" --description "EKS SG" --vpc-id "$VPC_ID" --query 'GroupId' --output text)

  echo "Creating IAM Roles..."
  CLUSTER_ROLE_ARN=$(aws iam create-role --role-name "$CLUSTER_ROLE" \
    --assume-role-policy-document '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"eks.amazonaws.com"},"Action":"sts:AssumeRole"}]}' \
    --query 'Role.Arn' --output text)
  aws iam attach-role-policy --role-name "$CLUSTER_ROLE" --policy-arn arn:aws:iam::aws:policy/AmazonEKSClusterPolicy

  NODE_ROLE_ARN=$(aws iam create-role --role-name "$NODE_ROLE" \
    --assume-role-policy-document '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"ec2.amazonaws.com"},"Action":"sts:AssumeRole"}]}' \
    --query 'Role.Arn' --output text)
  aws iam attach-role-policy --role-name "$NODE_ROLE" --policy-arn arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy
  aws iam attach-role-policy --role-name "$NODE_ROLE" --policy-arn arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy
  aws iam attach-role-policy --role-name "$NODE_ROLE" --policy-arn arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly

  echo "Creating EKS Cluster '${CLUSTER_NAME}'..."
  aws eks create-cluster \
    --name "$CLUSTER_NAME" \
    --kubernetes-version "$K8S_VERSION" \
    --role-arn "$CLUSTER_ROLE_ARN" \
    --resources-vpc-config "subnetIds=${SUBNET_1},${SUBNET_2},securityGroupIds=${SG_ID}" >/dev/null
  aws eks wait cluster-active --name "$CLUSTER_NAME"

  echo "Creating Nodegroup '${NODEGROUP}'..."
  aws eks create-nodegroup \
    --cluster-name "$CLUSTER_NAME" \
    --nodegroup-name "$NODEGROUP" \
    --node-role "$NODE_ROLE_ARN" \
    --subnets "$SUBNET_1" "$SUBNET_2" \
    --instance-types t3.medium \
    --scaling-config minSize=1,maxSize=3,desiredSize=2 >/dev/null
  aws eks wait nodegroup-active --cluster-name "$CLUSTER_NAME" --nodegroup-name "$NODEGROUP"

  aws eks update-kubeconfig --name "$CLUSTER_NAME" --region "$REGION"
  kubectl get nodes

elif [ "$ACTION" = "delete" ]; then
  echo "Deleting EKS Nodegroup and Cluster..."
  aws eks delete-nodegroup --cluster-name "$CLUSTER_NAME" --nodegroup-name "$NODEGROUP" >/dev/null 2>&1 || true
  aws eks wait nodegroup-deleted --cluster-name "$CLUSTER_NAME" --nodegroup-name "$NODEGROUP" 2>/dev/null || true

  aws eks delete-cluster --name "$CLUSTER_NAME" >/dev/null 2>&1 || true
  aws eks wait cluster-deleted --name "$CLUSTER_NAME" 2>/dev/null || true

  echo "Deleting IAM Roles..."
  aws iam detach-role-policy --role-name "$NODE_ROLE" --policy-arn arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy 2>/dev/null || true
  aws iam detach-role-policy --role-name "$NODE_ROLE" --policy-arn arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy 2>/dev/null || true
  aws iam detach-role-policy --role-name "$NODE_ROLE" --policy-arn arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly 2>/dev/null || true
  aws iam delete-role --role-name "$NODE_ROLE" 2>/dev/null || true

  aws iam detach-role-policy --role-name "$CLUSTER_ROLE" --policy-arn arn:aws:iam::aws:policy/AmazonEKSClusterPolicy 2>/dev/null || true
  aws iam delete-role --role-name "$CLUSTER_ROLE" 2>/dev/null || true

  echo "Deleting VPC Resources..."
  VPC_ID=$(aws ec2 describe-vpcs --filters "Name=tag:Name,Values=${VPC_NAME}" --query 'Vpcs[0].VpcId' --output text 2>/dev/null || true)
  if [ -n "$VPC_ID" ] && [ "$VPC_ID" != "None" ]; then
    for SG in $(aws ec2 describe-security-groups --filters "Name=vpc-id,Values=${VPC_ID}" --query "SecurityGroups[?GroupName!='default'].GroupId" --output text); do
      aws ec2 delete-security-group --group-id "$SG" 2>/dev/null || true
    done
    for RT in $(aws ec2 describe-route-tables --filters "Name=vpc-id,Values=${VPC_ID}" --query "RouteTables[?Associations[?Main==\`true\`] | length(@) == \`0\`].RouteTableId" --output text); do
      for ASSOC in $(aws ec2 describe-route-tables --route-table-ids "$RT" --query "RouteTables[0].Associations[?!Main].RouteTableAssociationId" --output text); do
        aws ec2 disassociate-route-table --association-id "$ASSOC" 2>/dev/null || true
      done
      aws ec2 delete-route-table --route-table-id "$RT" 2>/dev/null || true
    done
    for SUB in $(aws ec2 describe-subnets --filters "Name=vpc-id,Values=${VPC_ID}" --query 'Subnets[].SubnetId' --output text); do
      aws ec2 delete-subnet --subnet-id "$SUB" 2>/dev/null || true
    done
    for IGW in $(aws ec2 describe-internet-gateways --filters "Name=attachment.vpc-id,Values=${VPC_ID}" --query 'InternetGateways[].InternetGatewayId' --output text); do
      aws ec2 detach-internet-gateway --internet-gateway-id "$IGW" --vpc-id "$VPC_ID" 2>/dev/null || true
      aws ec2 delete-internet-gateway --internet-gateway-id "$IGW" 2>/dev/null || true
    done
    aws ec2 delete-vpc --vpc-id "$VPC_ID" 2>/dev/null || true
  fi
  echo "Deleted AWS CLI EKS stack '${CLUSTER_NAME}'."
fi
