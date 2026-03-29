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

        # --- LOGGING: Firehose mein bhejo ---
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
        # --- LOGGING END ---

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
