#!/bin/bash

#################################################################
# Secure Payment API - Full Cleanup Script
# 
# Ye script poora Payment API infrastructure delete karta hai.
# Order matter karta hai — pehle dependent resources, fir parent.
#
# Usage: ./cleanup.sh
#################################################################

REGION="ap-south-1"
ACCOUNT_ID=$(aws sts get-caller-identity --query "Account" --output text)

echo "============================================"
echo "  Secure Payment API - CLEANUP Starting"
echo "  Account: $ACCOUNT_ID"
echo "  Region:  $REGION"
echo "============================================"
echo ""
echo "⚠️  WARNING: This will DELETE all Payment API resources!"
read -p "Type 'yes' to confirm: " CONFIRM

if [ "$CONFIRM" != "yes" ]; then
  echo "❌ Cleanup cancelled."
  exit 1
fi

echo ""

# ──────────────────────────────────────────────
# STEP 1: Delete API Gateway
# ──────────────────────────────────────────────
echo "🗑️  Step 1: Deleting API Gateway..."

API_ID=$(aws apigateway get-rest-apis \
  --query "items[?name=='PaymentAPI'].id" \
  --output text \
  --region $REGION 2>/dev/null)

if [ -n "$API_ID" ] && [ "$API_ID" != "None" ]; then
  aws apigateway delete-rest-api --rest-api-id $API_ID --region $REGION 2>/dev/null
  echo "   ✅ API Gateway deleted ($API_ID)"
else
  echo "   ⏭️  API Gateway not found, skipping"
fi

# ──────────────────────────────────────────────
# STEP 2: Delete Lambda Functions
# ──────────────────────────────────────────────
echo ""
echo "🗑️  Step 2: Deleting Lambda Functions..."

aws lambda delete-function --function-name PaymentSign --region $REGION 2>/dev/null && \
  echo "   ✅ PaymentSign deleted" || echo "   ⏭️  PaymentSign not found"

aws lambda delete-function --function-name PaymentVerify --region $REGION 2>/dev/null && \
  echo "   ✅ PaymentVerify deleted" || echo "   ⏭️  PaymentVerify not found"

# ──────────────────────────────────────────────
# STEP 3: Delete Kinesis Firehose
# ──────────────────────────────────────────────
echo ""
echo "🗑️  Step 3: Deleting Kinesis Firehose..."

aws firehose delete-delivery-stream \
  --delivery-stream-name PaymentAPILogs \
  --region $REGION 2>/dev/null && \
  echo "   ✅ Firehose PaymentAPILogs deleted" || echo "   ⏭️  Firehose not found"

# ──────────────────────────────────────────────
# STEP 4: Delete Glue Resources
# ──────────────────────────────────────────────
echo ""
echo "🗑️  Step 4: Deleting Glue Resources..."

aws glue delete-crawler --name PaymentLogsCrawler --region $REGION 2>/dev/null && \
  echo "   ✅ Glue Crawler deleted" || echo "   ⏭️  Crawler not found"

aws glue delete-table \
  --database-name payment_api_db \
  --name payment_logs \
  --region $REGION 2>/dev/null && \
  echo "   ✅ Glue Table deleted" || echo "   ⏭️  Table not found"

aws glue delete-database \
  --name payment_api_db \
  --region $REGION 2>/dev/null && \
  echo "   ✅ Glue Database deleted" || echo "   ⏭️  Database not found"

# ──────────────────────────────────────────────
# STEP 5: Delete S3 Buckets
# ──────────────────────────────────────────────
echo ""
echo "🗑️  Step 5: Deleting S3 Buckets..."

aws s3 rm "s3://payment-api-logs-${ACCOUNT_ID}" --recursive --region $REGION 2>/dev/null
aws s3 rb "s3://payment-api-logs-${ACCOUNT_ID}" --region $REGION 2>/dev/null && \
  echo "   ✅ Logs bucket deleted" || echo "   ⏭️  Logs bucket not found"

aws s3 rm "s3://athena-results-${ACCOUNT_ID}" --recursive --region $REGION 2>/dev/null
aws s3 rb "s3://athena-results-${ACCOUNT_ID}" --region $REGION 2>/dev/null && \
  echo "   ✅ Athena results bucket deleted" || echo "   ⏭️  Athena bucket not found"

# ──────────────────────────────────────────────
# STEP 6: Delete IAM Roles & Policies
# ──────────────────────────────────────────────
echo ""
echo "🗑️  Step 6: Deleting IAM Roles & Policies..."

# PaymentAPILambdaRole
aws iam delete-role-policy --role-name PaymentAPILambdaRole --policy-name KMSSignVerifyPolicy 2>/dev/null
aws iam delete-role-policy --role-name PaymentAPILambdaRole --policy-name FirehoseLogPolicy 2>/dev/null
aws iam detach-role-policy --role-name PaymentAPILambdaRole \
  --policy-arn arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole 2>/dev/null
aws iam delete-role --role-name PaymentAPILambdaRole 2>/dev/null && \
  echo "   ✅ PaymentAPILambdaRole deleted" || echo "   ⏭️  Lambda role not found"

# FirehoseDeliveryRole
aws iam delete-role-policy --role-name FirehoseDeliveryRole --policy-name S3DeliveryPolicy 2>/dev/null
aws iam delete-role --role-name FirehoseDeliveryRole 2>/dev/null && \
  echo "   ✅ FirehoseDeliveryRole deleted" || echo "   ⏭️  Firehose role not found"

# GlueCrawlerRole
aws iam delete-role-policy --role-name GlueCrawlerRole --policy-name GlueS3Access 2>/dev/null
aws iam detach-role-policy --role-name GlueCrawlerRole \
  --policy-arn arn:aws:iam::aws:policy/service-role/AWSGlueServiceRole 2>/dev/null
aws iam delete-role --role-name GlueCrawlerRole 2>/dev/null && \
  echo "   ✅ GlueCrawlerRole deleted" || echo "   ⏭️  Glue role not found"

# ──────────────────────────────────────────────
# STEP 7: Schedule KMS Key Deletion
# ──────────────────────────────────────────────
echo ""
echo "🗑️  Step 7: Scheduling KMS Key Deletion..."

# Find KMS key by description
KMS_KEY_ID=$(aws kms list-keys --region $REGION --query "Keys[].KeyId" --output text 2>/dev/null)

for KEY in $KMS_KEY_ID; do
  DESC=$(aws kms describe-key --key-id $KEY --region $REGION \
    --query "KeyMetadata.Description" --output text 2>/dev/null)
  
  if [[ "$DESC" == *"Payment API"* ]]; then
    KEY_STATE=$(aws kms describe-key --key-id $KEY --region $REGION \
      --query "KeyMetadata.KeyState" --output text 2>/dev/null)
    
    if [ "$KEY_STATE" == "Enabled" ]; then
      aws kms schedule-key-deletion \
        --key-id $KEY \
        --pending-window-in-days 7 \
        --region $REGION 2>/dev/null && \
        echo "   ✅ KMS Key $KEY scheduled for deletion (7 days)" || \
        echo "   ⚠️  Could not schedule KMS key deletion"
    else
      echo "   ⏭️  KMS Key $KEY already in state: $KEY_STATE"
    fi
  fi
done

# ──────────────────────────────────────────────
# STEP 8: Delete CloudWatch Log Groups
# ──────────────────────────────────────────────
echo ""
echo "🗑️  Step 8: Deleting CloudWatch Log Groups..."

aws logs delete-log-group --log-group-name /aws/lambda/PaymentSign --region $REGION 2>/dev/null && \
  echo "   ✅ PaymentSign log group deleted" || echo "   ⏭️  Log group not found"

aws logs delete-log-group --log-group-name /aws/lambda/PaymentVerify --region $REGION 2>/dev/null && \
  echo "   ✅ PaymentVerify log group deleted" || echo "   ⏭️  Log group not found"

# ──────────────────────────────────────────────
# CLEANUP TEMP FILES
# ──────────────────────────────────────────────
rm -f /tmp/lambda-trust-policy.json /tmp/kms-policy.json
rm -f /tmp/firehose-trust-policy.json /tmp/firehose-s3-policy.json
rm -f /tmp/firehose-lambda-policy.json /tmp/glue-trust-policy.json
rm -f /tmp/glue-s3-policy.json
rm -rf /tmp/lambda-sign /tmp/lambda-verify

echo ""
echo "============================================"
echo "  ✅ CLEANUP COMPLETE!"
echo "============================================"
echo ""
echo "  All resources deleted except:"
echo "  - KMS Key: Scheduled for deletion in 7 days"
echo "    (No billing impact - free under 20K requests/month)"
echo ""
echo "  To redeploy: ./deploy.sh"
echo "============================================"
