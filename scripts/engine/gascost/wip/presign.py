#!/usr/bin/env python3
# presign.py KEY (env: RR_S3_ENDPOINT, RR_S3_BUCKET, RR_S3_KEY_ID, RR_S3_SECRET) NPARTS OUT: start a multipart upload of KEY in the R2 bucket and write
# NPARTS presigned upload-part URLs (7 days) to OUT, one per line, after a first line with the upload id.
# complete: presign.py --complete KEY UPLOAD_ID ETAGS_FILE (lines "partno etag")
import sys, os, boto3
from botocore.config import Config
E=os.environ['RR_S3_ENDPOINT']; B=os.environ['RR_S3_BUCKET']
s3=boto3.client('s3', endpoint_url=E, region_name='auto', aws_access_key_id=os.environ['RR_S3_KEY_ID'],
  aws_secret_access_key=os.environ['RR_S3_SECRET'], config=Config(signature_version='s3v4'))
if sys.argv[1] == '--complete':
    key, uid, ef = sys.argv[2:5]
    parts=[{'PartNumber':int(a),'ETag':b} for a,b in (l.split() for l in open(ef) if l.strip())]
    parts.sort(key=lambda p:p['PartNumber'])
    r=s3.complete_multipart_upload(Bucket=B, Key=key, UploadId=uid, MultipartUpload={'Parts':parts}); print(r.get('ETag'), len(parts))
elif sys.argv[1] == '--abort':
    s3.abort_multipart_upload(Bucket=B, Key=sys.argv[2], UploadId=sys.argv[3]); print('aborted')
elif sys.argv[1] == '--get':
    print(s3.generate_presigned_url('get_object', Params={'Bucket':B,'Key':sys.argv[2]}, ExpiresIn=604800))
else:
    key, n, out = sys.argv[1], int(sys.argv[2]), sys.argv[3]
    uid=s3.create_multipart_upload(Bucket=B, Key=key)['UploadId']
    with open(out,'w') as f:
        f.write(uid+'\n')
        for i in range(1,n+1):
            f.write(s3.generate_presigned_url('upload_part', Params={'Bucket':B,'Key':key,'UploadId':uid,'PartNumber':i}, ExpiresIn=604800)+'\n')
    print(uid)
