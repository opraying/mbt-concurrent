///|
#warnings("-struct_never_constructed")
priv struct RawR2Bucket {
  _unit : Unit
}

///|
#warnings("-struct_never_constructed")
priv struct RawR2Upload {
  _unit : Unit
}

///|
fn raw_env_get_r2(_env : RawEnv, _name : String) -> RawR2Bucket raise CfError {
  raise cf_unsupported("CfEnv::r2")
}

///|
#warnings("-unused_async")
async fn raw_r2_get(
  _bucket : RawR2Bucket,
  _key : String,
  _options : R2GetOptions,
) -> @Concurrent.Outcome[R2ObjectBody?, CfError] noraise {
  Failure(cf_unsupported("R2Bucket::get"))
}

///|
#warnings("-unused_async")
async fn raw_r2_get_stream(
  _bucket : RawR2Bucket,
  _key : String,
  _options : R2GetOptions,
) -> @Concurrent.Outcome[
  (R2ObjectMeta, @Stream.Stream[Bytes, CfError])?,
  CfError,
] noraise {
  Failure(cf_unsupported("R2Bucket::get_stream"))
}

///|
#warnings("-unused_async")
async fn raw_r2_head(
  _bucket : RawR2Bucket,
  _key : String,
) -> @Concurrent.Outcome[R2ObjectMeta?, CfError] noraise {
  Failure(cf_unsupported("R2Bucket::head"))
}

///|
#warnings("-unused_async")
async fn raw_r2_put(
  _bucket : RawR2Bucket,
  _key : String,
  _data : Bytes,
  _options : R2PutOptions,
) -> @Concurrent.Outcome[R2ObjectMeta, CfError] noraise {
  Failure(cf_unsupported("R2Bucket::put"))
}

///|
#warnings("-unused_async")
async fn raw_r2_delete_many(
  _bucket : RawR2Bucket,
  _keys : ArrayView[String],
) -> @Concurrent.Outcome[Unit, CfError] noraise {
  Failure(cf_unsupported("R2Bucket::delete"))
}

///|
#warnings("-unused_async")
async fn raw_r2_list(
  _bucket : RawR2Bucket,
  _options : R2ListOptions,
) -> @Concurrent.Outcome[R2ListResult, CfError] noraise {
  Failure(cf_unsupported("R2Bucket::list"))
}

///|
#warnings("-unused_async")
async fn raw_r2_create_multipart(
  _bucket : RawR2Bucket,
  _key : String,
  _options : R2PutOptions,
) -> @Concurrent.Outcome[R2MultipartUpload, CfError] noraise {
  Failure(cf_unsupported("R2Bucket::create_multipart_upload"))
}

///|
fn raw_r2_resume_multipart(
  _bucket : RawR2Bucket,
  _key : String,
  _upload_id : String,
) -> R2MultipartUpload raise CfError {
  raise cf_unsupported("R2Bucket::resume_multipart_upload")
}

///|
#warnings("-unused_async")
async fn raw_r2_upload_part(
  _upload : RawR2Upload,
  _part_number : Int32,
  _data : Bytes,
) -> @Concurrent.Outcome[R2UploadedPart, CfError] noraise {
  Failure(cf_unsupported("R2MultipartUpload::upload_part"))
}

///|
#warnings("-unused_async")
async fn raw_r2_complete_multipart(
  _upload : RawR2Upload,
  _parts : ArrayView[R2UploadedPart],
) -> @Concurrent.Outcome[R2ObjectMeta, CfError] noraise {
  Failure(cf_unsupported("R2MultipartUpload::complete"))
}

///|
#warnings("-unused_async")
async fn raw_r2_abort_multipart(
  _upload : RawR2Upload,
) -> @Concurrent.Outcome[Unit, CfError] noraise {
  Failure(cf_unsupported("R2MultipartUpload::abort"))
}
