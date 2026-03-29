#!/bin/bash

#################################################################
# Secure Payment API - Full Deployment Script
# 
# Ye script poora Payment API infrastructure create karta hai:
# KMS Key → IAM Roles → Lambda Functions → API Gateway → 
# Kinesis Firehose → S3 → Glue Crawler
#
# Usage: ./deploy.sh
# Cleanup: ./cleanup.sh
#################################################################

set -e  # Koi bhi command fail ho toh script ruk jaaye

REGION="ap-south-1"
ACCOUNT_ID=$(aws sts get-caller-identity --query "Account" --output text)
PROJECT_TAG="PaymentAPILab"

echo "============================================"
echo "  Secure Payment API - Deployment Starting"
echo "  Account: $ACCOUNT_ID"
echo "  Region:  $REGION"
echo "============================================"
echo ""

# ──────────────────────────────────────────────
# STEP 1: AWS KMS Asymmetric Key
# ──────────────────────────────────────────────
echo "🔑 Step 1: Creating KMS Asymmetric Key..."

KMS_KEY_ID=$(aws kms create-key \
  --key-spec RSA_2048 \
  --key-usage SIGN_VERIFY \
  --description "Payment API Signing Key - Lab" \
  --tags TagKey=Project,TagValue=$PROJECT_TAG \
  --query "KeyMetadata.KeyId" \
  --output text \
  --region $REGION)

echo "   ✅ KMS Key Created: $KMS_KEY_ID"

# ──────────────────────────────────────────────
# STEP 2: IAM Roles & Policies
# ──────────────────────────────────────────────
echo ""
echo "🛡️  Step 2: Creating IAM Roles & Policies..."

# Lambda Trust Policy
cat > /tmp/lambda-trust-policy.json << 'EOF'
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": { "Service": "lambda.amazonaws.com" },
      "Action": "sts:AssumeRole"
    }
  ]
}
EOF

aws iam create-role \
  --role-name PaymentAPILambdaRole \
  --assume-role-policy-document file:///tmp/lambda-trust-policy.json \
  --tags Key=Project,Value=$PROJECT_TAG \
  --output text --query "Role.Arn" > /dev/null

LAMBDA_ROLE_ARN="arn:aws:iam::${ACCOUNT_ID}:role/PaymentAPILambdaRole"
echo "   ✅ Lambda Role Created"

# KMS Permission for Lambda
cat > /tmp/kms-policy.json << EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": ["kms:Sign", "kms:Verify", "kms:GetPublicKey"],
      "Resource": "arn:aws:kms:${REGION}:${ACCOUNT_ID}:key/${KMS_KEY_ID}"
    }
  ]
}
EOF

aws iam put-role-policy \
  --role-name PaymentAPILambdaRole \
  --policy-name KMSSignVerifyPolicy \
  --policy-document file:///tmp/kms-policy.json

# Firehose Permission for Lambda
cat > /tmp/firehose-lambda-policy.json << EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": ["firehose:PutRecord", "firehose:PutRecordBatch"],
      "Resource": "arn:aws:firehose:${REGION}:${ACCOUNT_ID}:deliverystream/PaymentAPILogs"
    }
  ]
}
EOF

aws iam put-role-policy \
  --role-name PaymentAPILambdaRole \
  --policy-name FirehoseLogPolicy \
  --policy-document file:///tmp/firehose-lambda-policy.json

# CloudWatch Logs Permission
aws iam attach-role-policy \
  --role-name PaymentAPILambdaRole \
  --policy-arn arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole

echo "   ✅ Lambda Policies Attached (KMS + Firehose + CloudWatch)"

# Firehose Delivery Role
cat > /tmp/firehose-trust-policy.json << 'EOF'
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": { "Service": "firehose.amazonaws.com" },
      "Action": "sts:AssumeRole"
    }
  ]
}
EOF

aws iam create-role \
  --role-name FirehoseDeliveryRole \
  --assume-role-policy-document file:///tmp/firehose-trust-policy.json \
  --tags Key=Project,Value=$PROJECT_TAG > /dev/null

cat > /tmp/firehose-s3-policy.json << EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": ["s3:PutObject", "s3:GetBucketLocation", "s3:ListBucket"],
      "Resource": [
        "arn:aws:s3:::payment-api-logs-${ACCOUNT_ID}",
        "arn:aws:s3:::payment-api-logs-${ACCOUNT_ID}/*"
      ]
    }
  ]
}
EOF

aws iam put-role-policy \
  --role-name FirehoseDeliveryRole \
  --policy-name S3DeliveryPolicy \
  --policy-document file:///tmp/firehose-s3-policy.json

echo "   ✅ Firehose Role Created"

# Glue Crawler Role
cat > /tmp/glue-trust-policy.json << 'EOF'
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": { "Service": "glue.amazonaws.com" },
      "Action": "sts:AssumeRole"
    }
  ]
}
EOF

aws iam create-role \
  --role-name GlueCrawlerRole \
  --assume-role-policy-document file:///tmp/glue-trust-policy.json \
  --tags Key=Project,Value=$PROJECT_TAG > /dev/null

aws iam attach-role-policy \
  --role-name GlueCrawlerRole \
  --policy-arn arn:aws:iam::aws:policy/service-role/AWSGlueServiceRole

cat > /tmp/glue-s3-policy.json << EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": ["s3:GetObject", "s3:ListBucket"],
      "Resource": [
        "arn:aws:s3:::payment-api-logs-${ACCOUNT_ID}",
        "arn:aws:s3:::payment-api-logs-${ACCOUNT_ID}/*"
      ]
    }
  ]
}
EOF

aws iam put-role-policy \
  --role-name GlueCrawlerRole \
  --policy-name GlueS3Access \
  --policy-document file:///tmp/glue-s3-policy.json

echo "   ✅ Glue Crawler Role Created"

# IAM roles propagate hone mein thoda time lagta hai
echo "   ⏳ Waiting 10 seconds for IAM role propagation..."
sleep 10

# ──────────────────────────────────────────────
# STEP 3: Lambda Functions
# ──────────────────────────────────────────────
echo ""
echo "⚡ Step 3: Creating Lambda Functions..."

# Sign Lambda
mkdir -p /tmp/lambda-sign /tmp/lambda-verify

cat > /tmp/lambda-sign/index.py << 'PYEOF'
import json
import boto3
import base64
import os
import datetime

kms_client = boto3.client('kms', region_name='ap-south-1')
firehose_client = boto3.client('firehose', region_name='ap-south-1')

KMS_KEY_ID = os.environ.get('KMS_KEY_ID')
STREAM_NAME = os.environ.get('FIREHOSE_STREAM', 'PaymentAPILogs')

def lambda_handler(event, context):
    try:
        body = json.loads(event.get('body', '{}'))
        message = json.dumps(body, sort_keys=True)
        message_bytes = message.encode('utf-8')

        response = kms_client.sign(
            KeyId=KMS_KEY_ID,
            Message=message_bytes,
            MessageType='RAW',
            SigningAlgorithm='RSASSA_PKCS1_V1_5_SHA_256'
        )

        signature = base64.b64encode(response['Signature']).decode('utf-8')

        # Log to Firehose
        log_entry = {
            'timestamp': datetime.datetime.utcnow().isoformat(),
            'action': 'SIGN',
            'payment': body,
            'key_id': KMS_KEY_ID,
            'status': 'SUCCESS'
        }
        firehose_client.put_record(
            DeliveryStreamName=STREAM_NAME,
            Record={'Data': json.dumps(log_entry) + '\n'}
        )

        return {
            'statusCode': 200,
            'headers': {'Content-Type': 'application/json'},
            'body': json.dumps({
                'message': body,
                'signature': signature,
                'algorithm': 'RSASSA_PKCS1_V1_5_SHA_256',
                'key_id': KMS_KEY_ID
            })
        }
    except Exception as e:
        return {
            'statusCode': 500,
            'body': json.dumps({'error': str(e)})
        }
PYEOF

cd /tmp/lambda-sign && zip -j function.zip index.py > /dev/null

# Verify Lambda
cat > /tmp/lambda-verify/index.py << 'PYEOF'
import json
import boto3
import base64
import os

kms_client = boto3.client('kms', region_name='ap-south-1')

def lambda_handler(event, context):
    try:
        body = json.loads(event.get('body', '{}'))
        original_message = body.get('message', {})
        signature_b64 = body.get('signature', '')
        key_id = body.get('key_id', '')

        message = json.dumps(original_message, sort_keys=True)
        message_bytes = message.encode('utf-8')
        signature_bytes = base64.b64decode(signature_b64)

        response = kms_client.verify(
            KeyId=key_id,
            Message=message_bytes,
            MessageType='RAW',
            Signature=signature_bytes,
            SigningAlgorithm='RSASSA_PKCS1_V1_5_SHA_256'
        )

        is_valid = response['SignatureValid']

        return {
            'statusCode': 200 if is_valid else 400,
            'headers': {'Content-Type': 'application/json'},
            'body': json.dumps({
                'verified': is_valid,
                'payment': original_message if is_valid else None,
                'status': 'APPROVED' if is_valid else 'REJECTED'
            })
        }
    except Exception as e:
        return {
            'statusCode': 400,
            'body': json.dumps({'verified': False, 'error': str(e)})
        }
PYEOF

cd /tmp/lambda-verify && zip -j function.zip index.py > /dev/null

# Deploy both Lambdas
aws lambda create-function \
  --function-name PaymentSign \
  --runtime python3.12 \
  --handler index.lambda_handler \
  --role $LAMBDA_ROLE_ARN \
  --zip-file fileb:///tmp/lambda-sign/function.zip \
  --environment "Variables={KMS_KEY_ID=$KMS_KEY_ID}" \
  --timeout 30 \
  --tags Project=$PROJECT_TAG \
  --region $REGION > /dev/null

aws lambda create-function \
  --function-name PaymentVerify \
  --runtime python3.12 \
  --handler index.lambda_handler \
  --role $LAMBDA_ROLE_ARN \
  --zip-file fileb:///tmp/lambda-verify/function.zip \
  --environment "Variables={KMS_KEY_ID=$KMS_KEY_ID}" \
  --timeout 30 \
  --tags Project=$PROJECT_TAG \
  --region $REGION > /dev/null

echo "   ✅ PaymentSign Lambda Created"
echo "   ✅ PaymentVerify Lambda Created"

# ──────────────────────────────────────────────
# STEP 4: API Gateway
# ──────────────────────────────────────────────
echo ""
echo "🌐 Step 4: Creating API Gateway..."

API_ID=$(aws apigateway create-rest-api \
  --name "PaymentAPI" \
  --description "Secure Payment API with KMS signing" \
  --endpoint-configuration types=REGIONAL \
  --tags Project=$PROJECT_TAG \
  --query "id" \
  --output text \
  --region $REGION)

ROOT_RESOURCE_ID=$(aws apigateway get-resources \
  --rest-api-id $API_ID \
  --query "items[?path=='/'].id" \
  --output text \
  --region $REGION)

# Create /sign resource
SIGN_RESOURCE_ID=$(aws apigateway create-resource \
  --rest-api-id $API_ID \
  --parent-id $ROOT_RESOURCE_ID \
  --path-part "sign" \
  --query "id" \
  --output text \
  --region $REGION)

# Create /verify resource
VERIFY_RESOURCE_ID=$(aws apigateway create-resource \
  --rest-api-id $API_ID \
  --parent-id $ROOT_RESOURCE_ID \
  --path-part "verify" \
  --query "id" \
  --output text \
  --region $REGION)

# POST method + Lambda integration for /sign
aws apigateway put-method \
  --rest-api-id $API_ID \
  --resource-id $SIGN_RESOURCE_ID \
  --http-method POST \
  --authorization-type NONE \
  --region $REGION > /dev/null

aws apigateway put-integration \
  --rest-api-id $API_ID \
  --resource-id $SIGN_RESOURCE_ID \
  --http-method POST \
  --type AWS_PROXY \
  --integration-http-method POST \
  --uri "arn:aws:apigateway:${REGION}:lambda:path/2015-03-31/functions/arn:aws:lambda:${REGION}:${ACCOUNT_ID}:function:PaymentSign/invocations" \
  --region $REGION > /dev/null

# POST method + Lambda integration for /verify
aws apigateway put-method \
  --rest-api-id $API_ID \
  --resource-id $VERIFY_RESOURCE_ID \
  --http-method POST \
  --authorization-type NONE \
  --region $REGION > /dev/null

aws apigateway put-integration \
  --rest-api-id $API_ID \
  --resource-id $VERIFY_RESOURCE_ID \
  --http-method POST \
  --type AWS_PROXY \
  --integration-http-method POST \
  --uri "arn:aws:apigateway:${REGION}:lambda:path/2015-03-31/functions/arn:aws:lambda:${REGION}:${ACCOUNT_ID}:function:PaymentVerify/invocations" \
  --region $REGION > /dev/null

# Lambda invoke permissions for API Gateway
aws lambda add-permission \
  --function-name PaymentSign \
  --statement-id apigateway-sign \
  --action lambda:InvokeFunction \
  --principal apigateway.amazonaws.com \
  --source-arn "arn:aws:execute-api:${REGION}:${ACCOUNT_ID}:${API_ID}/*/POST/sign" \
  --region $REGION > /dev/null

aws lambda add-permission \
  --function-name PaymentVerify \
  --statement-id apigateway-verify \
  --action lambda:InvokeFunction \
  --principal apigateway.amazonaws.com \
  --source-arn "arn:aws:execute-api:${REGION}:${ACCOUNT_ID}:${API_ID}/*/POST/verify" \
  --region $REGION > /dev/null

# Deploy API
aws apigateway create-deployment \
  --rest-api-id $API_ID \
  --stage-name dev \
  --stage-description "Development stage" \
  --region $REGION > /dev/null

API_URL="https://${API_ID}.execute-api.${REGION}.amazonaws.com/dev"

echo "   ✅ API Gateway Created & Deployed"
echo "   📡 Sign URL:   ${API_URL}/sign"
echo "   📡 Verify URL: ${API_URL}/verify"

# ──────────────────────────────────────────────
# STEP 5: S3 + Kinesis Firehose
# ──────────────────────────────────────────────
echo ""
echo "📦 Step 5: Creating S3 Bucket & Kinesis Firehose..."

aws s3 mb "s3://payment-api-logs-${ACCOUNT_ID}" --region $REGION 2>/dev/null || true
aws s3 mb "s3://athena-results-${ACCOUNT_ID}" --region $REGION 2>/dev/null || true

aws firehose create-delivery-stream \
  --delivery-stream-name PaymentAPILogs \
  --delivery-stream-type DirectPut \
  --s3-destination-configuration \
    "RoleARN=arn:aws:iam::${ACCOUNT_ID}:role/FirehoseDeliveryRole,BucketARN=arn:aws:s3:::payment-api-logs-${ACCOUNT_ID},Prefix=payment-logs/,BufferingHints={SizeInMBs=1,IntervalInSeconds=60}" \
  --tags Key=Project,Value=$PROJECT_TAG \
  --region $REGION > /dev/null

echo "   ✅ S3 Buckets Created"
echo "   ✅ Kinesis Firehose Created"

# ──────────────────────────────────────────────
# STEP 6: Glue Database & Crawler
# ──────────────────────────────────────────────
echo ""
echo "🔍 Step 6: Creating Glue Database & Crawler..."

aws glue create-database \
  --database-input '{"Name": "payment_api_db", "Description": "Payment API logs database"}' \
  --region $REGION 2>/dev/null || true

aws glue create-crawler \
  --name PaymentLogsCrawler \
  --role GlueCrawlerRole \
  --database-name payment_api_db \
  --targets "{\"S3Targets\": [{\"Path\": \"s3://payment-api-logs-${ACCOUNT_ID}/payment-logs/\"}]}" \
  --tags Project=$PROJECT_TAG \
  --region $REGION 2>/dev/null || true

echo "   ✅ Glue Database & Crawler Created"

# ──────────────────────────────────────────────
# SUMMARY
# ──────────────────────────────────────────────
echo ""
echo "============================================"
echo "  ✅ DEPLOYMENT COMPLETE!"
echo "============================================"
echo ""
echo "  KMS Key ID:  $KMS_KEY_ID"
echo "  API URL:     $API_URL"
echo "  S3 Bucket:   payment-api-logs-${ACCOUNT_ID}"
echo ""
echo "  Test Sign:"
echo "  curl -s -X POST '${API_URL}/sign' \\"
echo "    -H 'Content-Type: application/json' \\"
echo "    -d '{\"amount\": 5000, \"from\": \"shashank\", \"to\": \"rajesh\", \"currency\": \"INR\"}'"
echo ""
echo "  Run Glue Crawler (after sending test requests):"
echo "  aws glue start-crawler --name PaymentLogsCrawler"
echo ""
echo "  Query with Athena:"
echo "  aws athena start-query-execution \\"
echo "    --query-string 'SELECT * FROM payment_api_db.payment_logs LIMIT 10;' \\"
echo "    --result-configuration 'OutputLocation=s3://athena-results-${ACCOUNT_ID}/'"
echo ""
echo "  Cleanup: ./cleanup.sh"
echo "============================================"
