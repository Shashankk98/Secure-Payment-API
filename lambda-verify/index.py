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
