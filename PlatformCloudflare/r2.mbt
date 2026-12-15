///|
/// Cloudflare R2 byte range specification (`offset`, `length`, or `suffix`).
#derive(Eq, @debug.Debug)
pub(all) struct R2Range {
  offset : Int64?
  length : Int64?
  suffix : Int64?
}

///|
/// Creates an `R2Range`.
pub fn R2Range::make(
  offset? : Int64,
  length? : Int64,
  suffix? : Int64,
) -> R2Range {
  { offset, length, suffix, }
}

///|
/// Conditional match predicates for `R2Bucket::get`.
#derive(Eq, @debug.Debug)
pub(all) struct R2Conditional {
  etag_matches : String?
  etag_does_not_match : String?
  uploaded_before_ms : Int64?
  uploaded_after_ms : Int64?
}

///|
/// Creates an `R2Conditional`.
pub fn R2Conditional::make(
  etag_matches? : String,
  etag_does_not_match? : String,
  uploaded_before_ms? : Int64,
  uploaded_after_ms? : Int64,
) -> R2Conditional {
  { etag_matches, etag_does_not_match, uploaded_before_ms, uploaded_after_ms, }
}

///|
/// Options passed to `R2Bucket::get` and `R2Bucket::get_stream`.
#derive(Eq, @debug.Debug)
pub(all) struct R2GetOptions {
  range : R2Range?
  only_if : R2Conditional?
}

///|
/// Creates `R2GetOptions`.
pub fn R2GetOptions::make(
  range? : R2Range,
  only_if? : R2Conditional,
) -> R2GetOptions {
  { range, only_if, }
}

///|
/// Options passed to `R2Bucket::put` and `R2Bucket::put_text`.
#derive(Eq, @debug.Debug)
pub(all) struct R2PutOptions {
  content_type : String?
  cache_control : String?
  content_disposition : String?
  content_encoding : String?
  content_language : String?
  custom_metadata : Array[(String, String)]
}

///|
/// Creates `R2PutOptions`.
pub fn R2PutOptions::make(
  content_type? : String,
  cache_control? : String,
  content_disposition? : String,
  content_encoding? : String,
  content_language? : String,
  custom_metadata~ : ArrayView[(String, String)] = [],
) -> R2PutOptions {
  {
    content_type,
    cache_control,
    content_disposition,
    content_encoding,
    content_language,
    custom_metadata: custom_metadata.to_owned(),
  }
}

///|
/// Options passed to `R2Bucket::list`.
#derive(Eq, @debug.Debug)
pub(all) struct R2ListOptions {
  prefix : String?
  delimiter : String?
  cursor : String?
  limit : Int32?
}

///|
/// Creates `R2ListOptions`.
pub fn R2ListOptions::make(
  prefix? : String,
  delimiter? : String,
  cursor? : String,
  limit? : Int32,
) -> R2ListOptions {
  { prefix, delimiter, cursor, limit, }
}

///|
/// Metadata describing an object stored in Cloudflare R2.
#derive(Eq, @debug.Debug)
pub(all) struct R2ObjectMeta {
  key : String
  size : Int64
  etag : String
  content_type : String
  cache_control : String?
  content_disposition : String?
  content_encoding : String?
  content_language : String?
  uploaded : String
  custom_metadata : Array[(String, String)]
}

///|
/// Result of `R2Bucket::get` distinguishing missing objects from HTTP precondition mismatches (`412`/`304`).
#derive(Eq, @debug.Debug)
pub(all) enum R2GetResult {
  NotFound
  PreconditionFailed(R2ObjectMeta)
  Found(R2ObjectBody)
}

///|
/// Result of `R2Bucket::get_stream` distinguishing missing objects from HTTP precondition mismatches (`412`/`304`).
pub(all) enum R2StreamResult {
  NotFound
  PreconditionFailed(R2ObjectMeta)
  Stream(R2ObjectMeta, @Stream.Stream[Bytes, CfError])
}

///|
/// Materialized object payload + metadata returned by `R2Bucket::get`.
#derive(Eq, @debug.Debug)
pub(all) struct R2ObjectBody {
  meta : R2ObjectMeta
  body : Bytes
}

///|
/// Decodes `self.body` as UTF-8 text (lossy on invalid sequences).
pub fn R2ObjectBody::text(self : R2ObjectBody) -> String {
  @utf8.decode_lossy(self.body)
}

///|
/// Paginated listing result from `R2Bucket::list`.
#derive(Eq, @debug.Debug)
pub(all) struct R2ListResult {
  objects : Array[R2ObjectMeta]
  truncated : Bool
  cursor : String?
  delimited_prefixes : Array[String]
}

///|
/// Uploaded multipart part receipt returned by `R2MultipartUpload::upload_part`.
#derive(Eq, @debug.Debug)
pub(all) struct R2UploadedPart {
  part_number : Int32
  etag : String
}

///|
/// Cloudflare R2 bucket binding (`env.BUCKET`).
#warnings("-struct_never_constructed")
pub struct R2Bucket {
  priv raw : RawR2Bucket
  name : String
}

///|
/// Active R2 multipart upload handle.
#warnings("-struct_never_constructed")
pub struct R2MultipartUpload {
  priv raw : RawR2Upload
  key : String
  upload_id : String
}

///|
/// Fetches object bytes + metadata (`NotFound` when absent, `PreconditionFailed(meta)` when `only_if` fails).
pub async fn R2Bucket::get(
  self : R2Bucket,
  key : String,
  options~ : R2GetOptions = R2GetOptions::make(),
) -> @Concurrent.Outcome[R2GetResult, CfError] noraise {
  raw_r2_get(self.raw, key, options)
}

///|
/// Convenience helper fetching an R2 object and decoding it as UTF-8 text (`None` on missing or failed preconditions).
pub async fn R2Bucket::get_text(
  self : R2Bucket,
  key : String,
  options~ : R2GetOptions = R2GetOptions::make(),
) -> @Concurrent.Outcome[(R2ObjectMeta, String)?, CfError] noraise {
  match raw_r2_get(self.raw, key, options) {
    Success(Found(obj)) => Success(Some((obj.meta, obj.text())))
    Success(NotFound) | Success(PreconditionFailed(_)) => Success(None)
    Failure(e) => Failure(e)
    FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
    Interrupted(i) => Interrupted(i)
    InterruptedWithCleanup(i, c) => InterruptedWithCleanup(i, c)
    Defect(d) => Defect(d)
  }
}

///|
/// Streams an R2 object body as `@Stream.Stream[Bytes, CfError]` via its Web `ReadableStream`.
pub async fn R2Bucket::get_stream(
  self : R2Bucket,
  key : String,
  options~ : R2GetOptions = R2GetOptions::make(),
) -> @Concurrent.Outcome[R2StreamResult, CfError] noraise {
  raw_r2_get_stream(self.raw, key, options)
}

///|
/// Fetches object metadata without reading the object body.
pub async fn R2Bucket::head(
  self : R2Bucket,
  key : String,
) -> @Concurrent.Outcome[R2ObjectMeta?, CfError] noraise {
  raw_r2_head(self.raw, key)
}

///|
/// Writes `data` under `key` with optional metadata/content-type.
pub async fn R2Bucket::put(
  self : R2Bucket,
  key : String,
  data : Bytes,
  options~ : R2PutOptions = R2PutOptions::make(),
) -> @Concurrent.Outcome[R2ObjectMeta, CfError] noraise {
  raw_r2_put(self.raw, key, data, options)
}

///|
/// Writes UTF-8 `text` under `key`.
pub async fn R2Bucket::put_text(
  self : R2Bucket,
  key : String,
  text : String,
  content_type~ : String = "text/plain; charset=utf-8",
  custom_metadata~ : ArrayView[(String, String)] = [],
) -> @Concurrent.Outcome[R2ObjectMeta, CfError] noraise {
  raw_r2_put(
    self.raw,
    key,
    @utf8.encode(text),
    R2PutOptions::make(content_type~, custom_metadata~),
  )
}

///|
/// Deletes a single object from R2.
pub async fn R2Bucket::delete(
  self : R2Bucket,
  key : String,
) -> @Concurrent.Outcome[Unit, CfError] noraise {
  raw_r2_delete_many(self.raw, [key])
}

///|
/// Deletes multiple objects from R2 in a single API call.
pub async fn R2Bucket::delete_many(
  self : R2Bucket,
  keys : ArrayView[String],
) -> @Concurrent.Outcome[Unit, CfError] noraise {
  raw_r2_delete_many(self.raw, keys)
}

///|
/// Lists objects in R2 matching `options`.
pub async fn R2Bucket::list(
  self : R2Bucket,
  options~ : R2ListOptions = R2ListOptions::make(),
) -> @Concurrent.Outcome[R2ListResult, CfError] noraise {
  raw_r2_list(self.raw, options)
}

///|
/// Initiates a new R2 multipart upload for large objects.
pub async fn R2Bucket::create_multipart_upload(
  self : R2Bucket,
  key : String,
  options~ : R2PutOptions = R2PutOptions::make(),
) -> @Concurrent.Outcome[R2MultipartUpload, CfError] noraise {
  raw_r2_create_multipart(self.raw, key, options)
}

///|
/// Resumes an existing multipart upload by `key` and `upload_id`.
pub fn R2Bucket::resume_multipart_upload(
  self : R2Bucket,
  key : String,
  upload_id : String,
) -> R2MultipartUpload raise CfError {
  raw_r2_resume_multipart(self.raw, key, upload_id)
}

///|
/// Returns the upload ID of this multipart upload.
pub fn R2MultipartUpload::upload_id(self : R2MultipartUpload) -> String {
  self.upload_id
}

///|
/// Returns the target object key of this multipart upload.
pub fn R2MultipartUpload::key(self : R2MultipartUpload) -> String {
  self.key
}

///|
/// Uploads one part (1-based `part_number`).
pub async fn R2MultipartUpload::upload_part(
  self : R2MultipartUpload,
  part_number : Int32,
  data : Bytes,
) -> @Concurrent.Outcome[R2UploadedPart, CfError] noraise {
  raw_r2_upload_part(self.raw, part_number, data)
}

///|
/// Commits the multipart upload and returns final `R2ObjectMeta`.
pub async fn R2MultipartUpload::complete(
  self : R2MultipartUpload,
  parts : ArrayView[R2UploadedPart],
) -> @Concurrent.Outcome[R2ObjectMeta, CfError] noraise {
  raw_r2_complete_multipart(self.raw, parts)
}

///|
/// Aborts the in-progress multipart upload.
pub async fn R2MultipartUpload::abort(
  self : R2MultipartUpload,
) -> @Concurrent.Outcome[Unit, CfError] noraise {
  raw_r2_abort_multipart(self.raw)
}
