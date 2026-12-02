// Oracle fixtures. Generated with Node from the `jose` npm package 6.2.18 and
// Effect 4.1.7 `effect/jose`; see the tests in oracle_test.mbt.

///|
/// jose npm CompactEncrypt with a fixed CEK, IVs and p2s (p2c 1000): algorithm,
/// encryption, key (base64url, or the password for PBES2), the random draws in
/// the order Jwe::encrypt makes them, and the token.
let npm_jwe_fixtures : Array[
  (@Jose.JweKeyAlgorithm, @Jose.JweEncryption, String, Array[String], String),
] = [
  (
    Dir,
    A128GCM,
    "AQgPFh0kKzI5QEdOVVxjag",
    ["ZWxzeoGIj5adpKuy"],
    "eyJhbGciOiJkaXIiLCJlbmMiOiJBMTI4R0NNIn0..ZWxzeoGIj5adpKuy.La8pcipeEB9DCN7_hCNpAMDfGSrherRglVMntKnC9APrZLtwOzVLakByuIptFJKmnf2bjFPNQ38eaW7opkCo.Ri3SLEu5G3VTqf8Hv28ZBQ",
  ),
  (
    Dir,
    A256GCM,
    "AQgPFh0kKzI5QEdOVVxjanF4f4aNlJuiqbC3vsXM09o",
    ["ZWxzeoGIj5adpKuy"],
    "eyJhbGciOiJkaXIiLCJlbmMiOiJBMjU2R0NNIn0..ZWxzeoGIj5adpKuy.Qj2NaMWGQNzUtBi974sQUNFXrz9Y4GViNHLQTZwkomJkH5KA50Azcvv6lAZn-qfxPyHYvfu5BNBem-6rUpxA.JHd_21K_4zfWcudvQdbbmg",
  ),
  (
    Dir,
    A128CbcHs256,
    "AQgPFh0kKzI5QEdOVVxjanF4f4aNlJuiqbC3vsXM09o",
    ["ZWxzeoGIj5adpKuyucDHzg"],
    "eyJhbGciOiJkaXIiLCJlbmMiOiJBMTI4Q0JDLUhTMjU2In0..ZWxzeoGIj5adpKuyucDHzg.LcCkSdCPmg1sw-_ZX2_tTdffcCikMCq3tPfVGkzNJSNYFczIWytAlTMd6hR0J_c0467sS0jI5Ee0zmX2D9mLDg.JHOHafTalQtg12H1qKdpmA",
  ),
  (
    Dir,
    A256CbcHs512,
    "AQgPFh0kKzI5QEdOVVxjanF4f4aNlJuiqbC3vsXM09rh6O_2_QQLEhkgJy41PENKUVhfZm10e4KJkJeepayzug",
    ["ZWxzeoGIj5adpKuyucDHzg"],
    "eyJhbGciOiJkaXIiLCJlbmMiOiJBMjU2Q0JDLUhTNTEyIn0..ZWxzeoGIj5adpKuyucDHzg.wDfCjfDJvYKdntzT0IAZOK5lzhawCdsKe84ZXHzlNpNYhvaFN1yQOl3iQhrs2mDLWhjodflwsgnEOQArnIgv2A.x3niSE_2QRzeiAPsuu5oz_k2TheG8xF4pJtwa6gx-RQ",
  ),
  (
    A128KW,
    A128GCM,
    "HyYtNDtCSVBXXmVsc3qBiA",
    ["AQgPFh0kKzI5QEdOVVxjag", "ZWxzeoGIj5adpKuy"],
    "eyJhbGciOiJBMTI4S1ciLCJlbmMiOiJBMTI4R0NNIn0.1z5iAEz8MGlOftRxA8R_uT5RnwPcyqNi.ZWxzeoGIj5adpKuy.La8pcipeEB9DCN7_hCNpAMDfGSrherRglVMntKnC9APrZLtwOzVLakByuIptFJKmnf2bjFPNQ38eaW7opkCo.OD5yXqupERkrA1uMz1RXNQ",
  ),
  (
    A128KW,
    A256GCM,
    "HyYtNDtCSVBXXmVsc3qBiA",
    ["AQgPFh0kKzI5QEdOVVxjanF4f4aNlJuiqbC3vsXM09o", "ZWxzeoGIj5adpKuy"],
    "eyJhbGciOiJBMTI4S1ciLCJlbmMiOiJBMjU2R0NNIn0.LYteH9C4kpEq9NDAgMuKTTDo3SezhlnKtCZYlXJPZ7PHOF8eQ_XzrA.ZWxzeoGIj5adpKuy.Qj2NaMWGQNzUtBi974sQUNFXrz9Y4GViNHLQTZwkomJkH5KA50Azcvv6lAZn-qfxPyHYvfu5BNBem-6rUpxA.uiJ9eez-hiO0fTnebzQNKw",
  ),
  (
    A128KW,
    A128CbcHs256,
    "HyYtNDtCSVBXXmVsc3qBiA",
    ["AQgPFh0kKzI5QEdOVVxjanF4f4aNlJuiqbC3vsXM09o", "ZWxzeoGIj5adpKuyucDHzg"],
    "eyJhbGciOiJBMTI4S1ciLCJlbmMiOiJBMTI4Q0JDLUhTMjU2In0.LYteH9C4kpEq9NDAgMuKTTDo3SezhlnKtCZYlXJPZ7PHOF8eQ_XzrA.ZWxzeoGIj5adpKuyucDHzg.LcCkSdCPmg1sw-_ZX2_tTdffcCikMCq3tPfVGkzNJSNYFczIWytAlTMd6hR0J_c0467sS0jI5Ee0zmX2D9mLDg.PaaOrHqBJqBySDArrEWm1A",
  ),
  (
    A128KW,
    A256CbcHs512,
    "HyYtNDtCSVBXXmVsc3qBiA",
    [
      "AQgPFh0kKzI5QEdOVVxjanF4f4aNlJuiqbC3vsXM09rh6O_2_QQLEhkgJy41PENKUVhfZm10e4KJkJeepayzug",
      "ZWxzeoGIj5adpKuyucDHzg",
    ],
    "eyJhbGciOiJBMTI4S1ciLCJlbmMiOiJBMjU2Q0JDLUhTNTEyIn0.KhszvyumyGDSTyh7IreauSWGK2UBklikvf1ZPqT79sZBeO3xGQpTOcygTpGm-dLALGyx0H73Kys0OwLJOc9qz9_vdp536J14.ZWxzeoGIj5adpKuyucDHzg.wDfCjfDJvYKdntzT0IAZOK5lzhawCdsKe84ZXHzlNpNYhvaFN1yQOl3iQhrs2mDLWhjodflwsgnEOQArnIgv2A.CLDrV9o6o3tJw2uzlImF4N4uub9oxmX9D8R4fQ3sRqc",
  ),
  (
    A256KW,
    A128GCM,
    "HyYtNDtCSVBXXmVsc3qBiI-WnaSrsrnAx87V3OPq8fg",
    ["AQgPFh0kKzI5QEdOVVxjag", "ZWxzeoGIj5adpKuy"],
    "eyJhbGciOiJBMjU2S1ciLCJlbmMiOiJBMTI4R0NNIn0.hS03Iw9Vot06EzfDBP83upoiG7jc_ui_.ZWxzeoGIj5adpKuy.La8pcipeEB9DCN7_hCNpAMDfGSrherRglVMntKnC9APrZLtwOzVLakByuIptFJKmnf2bjFPNQ38eaW7opkCo.0y6EeleJRrBY2ZmYP9eBMw",
  ),
  (
    A256KW,
    A256GCM,
    "HyYtNDtCSVBXXmVsc3qBiI-WnaSrsrnAx87V3OPq8fg",
    ["AQgPFh0kKzI5QEdOVVxjanF4f4aNlJuiqbC3vsXM09o", "ZWxzeoGIj5adpKuy"],
    "eyJhbGciOiJBMjU2S1ciLCJlbmMiOiJBMjU2R0NNIn0.D7p5Hw2R6XN1Z6w1OPPUqZIE7Y8cNoYSW0YkIxG224snbnvzdSRMbg.ZWxzeoGIj5adpKuy.Qj2NaMWGQNzUtBi974sQUNFXrz9Y4GViNHLQTZwkomJkH5KA50Azcvv6lAZn-qfxPyHYvfu5BNBem-6rUpxA.Gm7JaIp9bDRX6iBMuirUwQ",
  ),
  (
    A256KW,
    A128CbcHs256,
    "HyYtNDtCSVBXXmVsc3qBiI-WnaSrsrnAx87V3OPq8fg",
    ["AQgPFh0kKzI5QEdOVVxjanF4f4aNlJuiqbC3vsXM09o", "ZWxzeoGIj5adpKuyucDHzg"],
    "eyJhbGciOiJBMjU2S1ciLCJlbmMiOiJBMTI4Q0JDLUhTMjU2In0.D7p5Hw2R6XN1Z6w1OPPUqZIE7Y8cNoYSW0YkIxG224snbnvzdSRMbg.ZWxzeoGIj5adpKuyucDHzg.LcCkSdCPmg1sw-_ZX2_tTdffcCikMCq3tPfVGkzNJSNYFczIWytAlTMd6hR0J_c0467sS0jI5Ee0zmX2D9mLDg.cAFSBihHyzowaDUcVk3e1Q",
  ),
  (
    A256KW,
    A256CbcHs512,
    "HyYtNDtCSVBXXmVsc3qBiI-WnaSrsrnAx87V3OPq8fg",
    [
      "AQgPFh0kKzI5QEdOVVxjanF4f4aNlJuiqbC3vsXM09rh6O_2_QQLEhkgJy41PENKUVhfZm10e4KJkJeepayzug",
      "ZWxzeoGIj5adpKuyucDHzg",
    ],
    "eyJhbGciOiJBMjU2S1ciLCJlbmMiOiJBMjU2Q0JDLUhTNTEyIn0.TujKftrkbYJMndQUsDmjQlRhFfhK6hasketYQxZkRFQJd19jT_v1SUs-ShyYGUurblg6W6YIEIGz9QNkBJmvwSL6_RWEZzx_.ZWxzeoGIj5adpKuyucDHzg.wDfCjfDJvYKdntzT0IAZOK5lzhawCdsKe84ZXHzlNpNYhvaFN1yQOl3iQhrs2mDLWhjodflwsgnEOQArnIgv2A.dTxAznFnlniXtO6t_f1iVaE14g2EuRwGKTESbVtr2Gk",
  ),
  (
    A128GCMKW,
    A128GCM,
    "HyYtNDtCSVBXXmVsc3qBiA",
    ["AQgPFh0kKzI5QEdOVVxjag", "ydDX3uXs8_oBCA8W", "ZWxzeoGIj5adpKuy"],
    "eyJhbGciOiJBMTI4R0NNS1ciLCJlbmMiOiJBMTI4R0NNIiwiaXYiOiJ5ZERYM3VYczhfb0JDQThXIiwidGFnIjoiVFVCUTJrVEtkNjI5SXNsOENfY1lpUSJ9.8USzio2UdhN9CJL6a6ZDMw.ZWxzeoGIj5adpKuy.La8pcipeEB9DCN7_hCNpAMDfGSrherRglVMntKnC9APrZLtwOzVLakByuIptFJKmnf2bjFPNQ38eaW7opkCo.u0Vat21iwdkA2PIO6TfjMg",
  ),
  (
    A128GCMKW,
    A256GCM,
    "HyYtNDtCSVBXXmVsc3qBiA",
    [
      "AQgPFh0kKzI5QEdOVVxjanF4f4aNlJuiqbC3vsXM09o", "ydDX3uXs8_oBCA8W", "ZWxzeoGIj5adpKuy",
    ],
    "eyJhbGciOiJBMTI4R0NNS1ciLCJlbmMiOiJBMjU2R0NNIiwiaXYiOiJ5ZERYM3VYczhfb0JDQThXIiwidGFnIjoiVHRESEw5cmQ3bF8zX0g1ZF90YS1XUSJ9.8USzio2UdhN9CJL6a6ZDM7hQ6X3lt-_gAs8DArBPgXk.ZWxzeoGIj5adpKuy.Qj2NaMWGQNzUtBi974sQUNFXrz9Y4GViNHLQTZwkomJkH5KA50Azcvv6lAZn-qfxPyHYvfu5BNBem-6rUpxA.fmOL6puRgFy5OhM3MPlTFw",
  ),
  (
    A128GCMKW,
    A128CbcHs256,
    "HyYtNDtCSVBXXmVsc3qBiA",
    [
      "AQgPFh0kKzI5QEdOVVxjanF4f4aNlJuiqbC3vsXM09o", "ydDX3uXs8_oBCA8W", "ZWxzeoGIj5adpKuyucDHzg",
    ],
    "eyJhbGciOiJBMTI4R0NNS1ciLCJlbmMiOiJBMTI4Q0JDLUhTMjU2IiwiaXYiOiJ5ZERYM3VYczhfb0JDQThXIiwidGFnIjoiVHRESEw5cmQ3bF8zX0g1ZF90YS1XUSJ9.8USzio2UdhN9CJL6a6ZDM7hQ6X3lt-_gAs8DArBPgXk.ZWxzeoGIj5adpKuyucDHzg.LcCkSdCPmg1sw-_ZX2_tTdffcCikMCq3tPfVGkzNJSNYFczIWytAlTMd6hR0J_c0467sS0jI5Ee0zmX2D9mLDg.X_gM_0wkH7foEW3lSnpA1Q",
  ),
  (
    A128GCMKW,
    A256CbcHs512,
    "HyYtNDtCSVBXXmVsc3qBiA",
    [
      "AQgPFh0kKzI5QEdOVVxjanF4f4aNlJuiqbC3vsXM09rh6O_2_QQLEhkgJy41PENKUVhfZm10e4KJkJeepayzug",
      "ydDX3uXs8_oBCA8W", "ZWxzeoGIj5adpKuyucDHzg",
    ],
    "eyJhbGciOiJBMTI4R0NNS1ciLCJlbmMiOiJBMjU2Q0JDLUhTNTEyIiwiaXYiOiJ5ZERYM3VYczhfb0JDQThXIiwidGFnIjoiMERWc1dIaXBHbnpiVWpPX1A4TVNxZyJ9.8USzio2UdhN9CJL6a6ZDM7hQ6X3lt-_gAs8DArBPgXnF9lTyHhX1-1LASQ3rlln4DkMYe-AJn2wz0y4XcT5D3Q.ZWxzeoGIj5adpKuyucDHzg.wDfCjfDJvYKdntzT0IAZOK5lzhawCdsKe84ZXHzlNpNYhvaFN1yQOl3iQhrs2mDLWhjodflwsgnEOQArnIgv2A.xYAiEMTleImoed-1EJhLBFlj8v-BwcTKIvz3Ym6cW4U",
  ),
  (
    A256GCMKW,
    A128GCM,
    "HyYtNDtCSVBXXmVsc3qBiI-WnaSrsrnAx87V3OPq8fg",
    ["AQgPFh0kKzI5QEdOVVxjag", "ydDX3uXs8_oBCA8W", "ZWxzeoGIj5adpKuy"],
    "eyJhbGciOiJBMjU2R0NNS1ciLCJlbmMiOiJBMTI4R0NNIiwiaXYiOiJ5ZERYM3VYczhfb0JDQThXIiwidGFnIjoiMlNkR1BiQjJEUHN3Z25QV0dOckg5dyJ9.3K0jK-5LnASP2N06eutkGg.ZWxzeoGIj5adpKuy.La8pcipeEB9DCN7_hCNpAMDfGSrherRglVMntKnC9APrZLtwOzVLakByuIptFJKmnf2bjFPNQ38eaW7opkCo.UsZ6fdkyopr-pRkG7qNC_w",
  ),
  (
    A256GCMKW,
    A256GCM,
    "HyYtNDtCSVBXXmVsc3qBiI-WnaSrsrnAx87V3OPq8fg",
    [
      "AQgPFh0kKzI5QEdOVVxjanF4f4aNlJuiqbC3vsXM09o", "ydDX3uXs8_oBCA8W", "ZWxzeoGIj5adpKuy",
    ],
    "eyJhbGciOiJBMjU2R0NNS1ciLCJlbmMiOiJBMjU2R0NNIiwiaXYiOiJ5ZERYM3VYczhfb0JDQThXIiwidGFnIjoiMTVKSXFldDBVWDdCWEpyUzhsSnJRQSJ9.3K0jK-5LnASP2N06eutkGoGarSjt27uvJKhJcV9kqP4.ZWxzeoGIj5adpKuy.Qj2NaMWGQNzUtBi974sQUNFXrz9Y4GViNHLQTZwkomJkH5KA50Azcvv6lAZn-qfxPyHYvfu5BNBem-6rUpxA.yB3o514BRS0bmgHFP5S09g",
  ),
  (
    A256GCMKW,
    A128CbcHs256,
    "HyYtNDtCSVBXXmVsc3qBiI-WnaSrsrnAx87V3OPq8fg",
    [
      "AQgPFh0kKzI5QEdOVVxjanF4f4aNlJuiqbC3vsXM09o", "ydDX3uXs8_oBCA8W", "ZWxzeoGIj5adpKuyucDHzg",
    ],
    "eyJhbGciOiJBMjU2R0NNS1ciLCJlbmMiOiJBMTI4Q0JDLUhTMjU2IiwiaXYiOiJ5ZERYM3VYczhfb0JDQThXIiwidGFnIjoiMTVKSXFldDBVWDdCWEpyUzhsSnJRQSJ9.3K0jK-5LnASP2N06eutkGoGarSjt27uvJKhJcV9kqP4.ZWxzeoGIj5adpKuyucDHzg.LcCkSdCPmg1sw-_ZX2_tTdffcCikMCq3tPfVGkzNJSNYFczIWytAlTMd6hR0J_c0467sS0jI5Ee0zmX2D9mLDg.4LQnibk1s3KcobB7pBRLIQ",
  ),
  (
    A256GCMKW,
    A256CbcHs512,
    "HyYtNDtCSVBXXmVsc3qBiI-WnaSrsrnAx87V3OPq8fg",
    [
      "AQgPFh0kKzI5QEdOVVxjanF4f4aNlJuiqbC3vsXM09rh6O_2_QQLEhkgJy41PENKUVhfZm10e4KJkJeepayzug",
      "ydDX3uXs8_oBCA8W", "ZWxzeoGIj5adpKuyucDHzg",
    ],
    "eyJhbGciOiJBMjU2R0NNS1ciLCJlbmMiOiJBMjU2Q0JDLUhTNTEyIiwiaXYiOiJ5ZERYM3VYczhfb0JDQThXIiwidGFnIjoiWDNlb0VUV3F5X0ItWF9iR21ELW9ZUSJ9.3K0jK-5LnASP2N06eutkGoGarSjt27uvJKhJcV9kqP47YZmThuzmcJWZcbR5Qk20mEFDprqabsC9fcotjZOUZg.ZWxzeoGIj5adpKuyucDHzg.wDfCjfDJvYKdntzT0IAZOK5lzhawCdsKe84ZXHzlNpNYhvaFN1yQOl3iQhrs2mDLWhjodflwsgnEOQArnIgv2A.AbrZOvCGxpkxreWxKI4f62a_N-bH11Lsw_fm8g9dkVk",
  ),
  (
    Pbes2Hs256A128KW,
    A128GCM,
    "correct horse battery staple",
    ["AQgPFh0kKzI5QEdOVVxjag", "MzpBSE9WXWRrcnmAh46VnA", "ZWxzeoGIj5adpKuy"],
    "eyJhbGciOiJQQkVTMi1IUzI1NitBMTI4S1ciLCJlbmMiOiJBMTI4R0NNIiwicDJjIjoxMDAwLCJwMnMiOiJNenBCU0U5V1hXUnJjbm1BaDQ2Vm5BIn0.VHplZIOxVsWmYTeVYzQlU-bg0no-NNqg.ZWxzeoGIj5adpKuy.La8pcipeEB9DCN7_hCNpAMDfGSrherRglVMntKnC9APrZLtwOzVLakByuIptFJKmnf2bjFPNQ38eaW7opkCo.fOEgqmSB6A7vg_zRISeDEw",
  ),
  (
    Pbes2Hs256A128KW,
    A256GCM,
    "correct horse battery staple",
    [
      "AQgPFh0kKzI5QEdOVVxjanF4f4aNlJuiqbC3vsXM09o", "MzpBSE9WXWRrcnmAh46VnA", "ZWxzeoGIj5adpKuy",
    ],
    "eyJhbGciOiJQQkVTMi1IUzI1NitBMTI4S1ciLCJlbmMiOiJBMjU2R0NNIiwicDJjIjoxMDAwLCJwMnMiOiJNenBCU0U5V1hXUnJjbm1BaDQ2Vm5BIn0.xRtIY_GDoeyrU4NJZW5j1fh--OVE_9D8B7Ya4Pz1XoYrFlaRE9GojA.ZWxzeoGIj5adpKuy.Qj2NaMWGQNzUtBi974sQUNFXrz9Y4GViNHLQTZwkomJkH5KA50Azcvv6lAZn-qfxPyHYvfu5BNBem-6rUpxA.KAKFbEvlAJj1XLqU_BT93g",
  ),
  (
    Pbes2Hs256A128KW,
    A128CbcHs256,
    "correct horse battery staple",
    [
      "AQgPFh0kKzI5QEdOVVxjanF4f4aNlJuiqbC3vsXM09o", "MzpBSE9WXWRrcnmAh46VnA", "ZWxzeoGIj5adpKuyucDHzg",
    ],
    "eyJhbGciOiJQQkVTMi1IUzI1NitBMTI4S1ciLCJlbmMiOiJBMTI4Q0JDLUhTMjU2IiwicDJjIjoxMDAwLCJwMnMiOiJNenBCU0U5V1hXUnJjbm1BaDQ2Vm5BIn0.xRtIY_GDoeyrU4NJZW5j1fh--OVE_9D8B7Ya4Pz1XoYrFlaRE9GojA.ZWxzeoGIj5adpKuyucDHzg.LcCkSdCPmg1sw-_ZX2_tTdffcCikMCq3tPfVGkzNJSNYFczIWytAlTMd6hR0J_c0467sS0jI5Ee0zmX2D9mLDg.OfDfLFZ2dSa11xYmSGWxFQ",
  ),
  (
    Pbes2Hs256A128KW,
    A256CbcHs512,
    "correct horse battery staple",
    [
      "AQgPFh0kKzI5QEdOVVxjanF4f4aNlJuiqbC3vsXM09rh6O_2_QQLEhkgJy41PENKUVhfZm10e4KJkJeepayzug",
      "MzpBSE9WXWRrcnmAh46VnA", "ZWxzeoGIj5adpKuyucDHzg",
    ],
    "eyJhbGciOiJQQkVTMi1IUzI1NitBMTI4S1ciLCJlbmMiOiJBMjU2Q0JDLUhTNTEyIiwicDJjIjoxMDAwLCJwMnMiOiJNenBCU0U5V1hXUnJjbm1BaDQ2Vm5BIn0.KVFPyRZWe748ZI6VWSc_X3993Y4Dz1JdG68DcYDD0gTMPGYw-YoxVkIn0u237ijlNwWiUzCW1HI2MlZm9hE5rx72gLrLDO8t.ZWxzeoGIj5adpKuyucDHzg.wDfCjfDJvYKdntzT0IAZOK5lzhawCdsKe84ZXHzlNpNYhvaFN1yQOl3iQhrs2mDLWhjodflwsgnEOQArnIgv2A.qbAJjoigWaN2KouWXOGKgC_E95UCJC6v4sYsaGk7ZMY",
  ),
  (
    Pbes2Hs512A256KW,
    A128GCM,
    "correct horse battery staple",
    ["AQgPFh0kKzI5QEdOVVxjag", "MzpBSE9WXWRrcnmAh46VnA", "ZWxzeoGIj5adpKuy"],
    "eyJhbGciOiJQQkVTMi1IUzUxMitBMjU2S1ciLCJlbmMiOiJBMTI4R0NNIiwicDJjIjoxMDAwLCJwMnMiOiJNenBCU0U5V1hXUnJjbm1BaDQ2Vm5BIn0.eFEFY5wQUen3qRby9k5km9lH00YmrlaC.ZWxzeoGIj5adpKuy.La8pcipeEB9DCN7_hCNpAMDfGSrherRglVMntKnC9APrZLtwOzVLakByuIptFJKmnf2bjFPNQ38eaW7opkCo.7IgGzVKFNBSmPHGf6PiffQ",
  ),
  (
    Pbes2Hs512A256KW,
    A256GCM,
    "correct horse battery staple",
    [
      "AQgPFh0kKzI5QEdOVVxjanF4f4aNlJuiqbC3vsXM09o", "MzpBSE9WXWRrcnmAh46VnA", "ZWxzeoGIj5adpKuy",
    ],
    "eyJhbGciOiJQQkVTMi1IUzUxMitBMjU2S1ciLCJlbmMiOiJBMjU2R0NNIiwicDJjIjoxMDAwLCJwMnMiOiJNenBCU0U5V1hXUnJjbm1BaDQ2Vm5BIn0.cwGsQwbIaFYans5767frZ1upykhyTMUkRWPKoh-IxwbPd2pp0JlplA.ZWxzeoGIj5adpKuy.Qj2NaMWGQNzUtBi974sQUNFXrz9Y4GViNHLQTZwkomJkH5KA50Azcvv6lAZn-qfxPyHYvfu5BNBem-6rUpxA.lsLk6IgcQ9LjMz72ZGFCiQ",
  ),
  (
    Pbes2Hs512A256KW,
    A128CbcHs256,
    "correct horse battery staple",
    [
      "AQgPFh0kKzI5QEdOVVxjanF4f4aNlJuiqbC3vsXM09o", "MzpBSE9WXWRrcnmAh46VnA", "ZWxzeoGIj5adpKuyucDHzg",
    ],
    "eyJhbGciOiJQQkVTMi1IUzUxMitBMjU2S1ciLCJlbmMiOiJBMTI4Q0JDLUhTMjU2IiwicDJjIjoxMDAwLCJwMnMiOiJNenBCU0U5V1hXUnJjbm1BaDQ2Vm5BIn0.cwGsQwbIaFYans5767frZ1upykhyTMUkRWPKoh-IxwbPd2pp0JlplA.ZWxzeoGIj5adpKuyucDHzg.LcCkSdCPmg1sw-_ZX2_tTdffcCikMCq3tPfVGkzNJSNYFczIWytAlTMd6hR0J_c0467sS0jI5Ee0zmX2D9mLDg._lbFjqA_qsL9fUAsvRYazA",
  ),
  (
    Pbes2Hs512A256KW,
    A256CbcHs512,
    "correct horse battery staple",
    [
      "AQgPFh0kKzI5QEdOVVxjanF4f4aNlJuiqbC3vsXM09rh6O_2_QQLEhkgJy41PENKUVhfZm10e4KJkJeepayzug",
      "MzpBSE9WXWRrcnmAh46VnA", "ZWxzeoGIj5adpKuyucDHzg",
    ],
    "eyJhbGciOiJQQkVTMi1IUzUxMitBMjU2S1ciLCJlbmMiOiJBMjU2Q0JDLUhTNTEyIiwicDJjIjoxMDAwLCJwMnMiOiJNenBCU0U5V1hXUnJjbm1BaDQ2Vm5BIn0.0K1DpXf2Jgbjd-7nx7traNAH5woZg1o5WtfQJJzV3Vu-GAg9IqCzNKA1BRdTmCGvKBfKnAJNT4oUIxK4PtapRTTIKB9OGvdZ.ZWxzeoGIj5adpKuyucDHzg.wDfCjfDJvYKdntzT0IAZOK5lzhawCdsKe84ZXHzlNpNYhvaFN1yQOl3iQhrs2mDLWhjodflwsgnEOQArnIgv2A.2tF_tdMNNEg4r3F4yObBiMHNv9CNbeQGpLdsIkapXnU",
  ),
]

///|
/// npm jose plaintext for npm_jwe_fixtures.
let npm_jwe_plaintext : String = "The true sign of intelligence is not knowledge but imagination."

///|
/// HMAC fixtures: algorithm, key (base64url), npm jose CompactSign with
/// {alg, kid}, npm jose SignJWT, Effect Jws.sign with kid, Effect Jwt.sign with typ JWT.
let hmac_fixtures : Array[
  (@Jose.JwsAlgorithm, String, String, String, String, String),
] = [
  (
    HS256,
    "CRAXHiUsMzpBSE9WXWRrcnmAh46VnKOqsbi_xs3U2-I",
    "eyJhbGciOiJIUzI1NiIsImtpZCI6ImstSFMyNTYifQ.eyJzdWIiOiJhbGljZSIsIm4iOjF9.TUxGGvuZlnIGeYAw1hMSnLPXcS3-6izek8_BsyJug9I",
    "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiJhbGljZSIsImF1ZCI6WyJhcGkiLCJ3ZWIiXSwiaWF0IjoxNzAwMDAwMDAwLCJleHAiOjE3MDAwMDM2MDAsIm5iZiI6MTcwMDAwMDAwMCwiaXNzIjoiaHR0cHM6Ly9pc3N1ZXIuZXhhbXBsZSJ9.hSJJTj6iDpQAnRFYv0zVuDRXgKKlmbPJd_IbtWQ32JU",
    "eyJhbGciOiJIUzI1NiIsImtpZCI6ImstSFMyNTYifQ.eyJzdWIiOiJhbGljZSIsIm4iOjF9.TUxGGvuZlnIGeYAw1hMSnLPXcS3-6izek8_BsyJug9I",
    "eyJhbGciOiJIUzI1NiIsImtpZCI6ImstSFMyNTYiLCJ0eXAiOiJKV1QifQ.eyJzdWIiOiJhbGljZSIsIm4iOjF9.DRQnCPC70esBQFbmbRs4IbzIsQgbdvfj4dPEVGALnzg",
  ),
  (
    HS384,
    "CRAXHiUsMzpBSE9WXWRrcnmAh46VnKOqsbi_xs3U2-Lp8Pf-BQwTGiEoLzY9REtS",
    "eyJhbGciOiJIUzM4NCIsImtpZCI6ImstSFMzODQifQ.eyJzdWIiOiJhbGljZSIsIm4iOjF9.Xllnvwp9bNfD_-St4UTt_TDLFfEirTsQYweU5DTiIG_R6cV1SDuJQ0DeXY_o_dSr",
    "eyJhbGciOiJIUzM4NCIsInR5cCI6IkpXVCJ9.eyJzdWIiOiJhbGljZSIsImF1ZCI6WyJhcGkiLCJ3ZWIiXSwiaWF0IjoxNzAwMDAwMDAwLCJleHAiOjE3MDAwMDM2MDAsIm5iZiI6MTcwMDAwMDAwMCwiaXNzIjoiaHR0cHM6Ly9pc3N1ZXIuZXhhbXBsZSJ9.V7hZoPEvJOhaIKPXJlo-ycB-Kga23E3zKuasW_169oimob8Cca53X00Rvl5S1iDX",
    "eyJhbGciOiJIUzM4NCIsImtpZCI6ImstSFMzODQifQ.eyJzdWIiOiJhbGljZSIsIm4iOjF9.Xllnvwp9bNfD_-St4UTt_TDLFfEirTsQYweU5DTiIG_R6cV1SDuJQ0DeXY_o_dSr",
    "eyJhbGciOiJIUzM4NCIsImtpZCI6ImstSFMzODQiLCJ0eXAiOiJKV1QifQ.eyJzdWIiOiJhbGljZSIsIm4iOjF9.7cbCklzuXOgu-Yav3lJWM3ZRjkeRaFVPt02SiNLa1npoQ5IFrOkYsZoCu4hYzvAf",
  ),
  (
    HS512,
    "CRAXHiUsMzpBSE9WXWRrcnmAh46VnKOqsbi_xs3U2-Lp8Pf-BQwTGiEoLzY9REtSWWBnbnV8g4qRmJ-mrbS7wg",
    "eyJhbGciOiJIUzUxMiIsImtpZCI6ImstSFM1MTIifQ.eyJzdWIiOiJhbGljZSIsIm4iOjF9.St1IC2jXXSINXS3brLZy2ijD6he6Rbq-d2cNfk5VXkRa2_FIbJMlAzyDxzIx4CvJDPg3mYGOn4nK6s5FxH1wyA",
    "eyJhbGciOiJIUzUxMiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiJhbGljZSIsImF1ZCI6WyJhcGkiLCJ3ZWIiXSwiaWF0IjoxNzAwMDAwMDAwLCJleHAiOjE3MDAwMDM2MDAsIm5iZiI6MTcwMDAwMDAwMCwiaXNzIjoiaHR0cHM6Ly9pc3N1ZXIuZXhhbXBsZSJ9.DW5asdunDsjxgmMuu8theWT9J_RwJ2vuFXVNBjzcLJK0SXqf4qyo1TYxAYy19gJxWL1EVpY1zhinHRZ0O5fTVQ",
    "eyJhbGciOiJIUzUxMiIsImtpZCI6ImstSFM1MTIifQ.eyJzdWIiOiJhbGljZSIsIm4iOjF9.St1IC2jXXSINXS3brLZy2ijD6he6Rbq-d2cNfk5VXkRa2_FIbJMlAzyDxzIx4CvJDPg3mYGOn4nK6s5FxH1wyA",
    "eyJhbGciOiJIUzUxMiIsImtpZCI6ImstSFM1MTIiLCJ0eXAiOiJKV1QifQ.eyJzdWIiOiJhbGljZSIsIm4iOjF9.L1sBDlubBDkRxuGTLTXi-4sLXimNpagHbe4dG13K6yVklJCAglJnDsU4GL4pMEBKPyhbItnsYLiACiEXymk2XA",
  ),
]

///|
/// npm jose calculateJwkThumbprint / calculateJwkThumbprintUri: JWK, SHA-256,
/// SHA-384, SHA-512, URI.
let thumbprint_fixtures : Array[(String, String, String, String, String)] = [
  (
    "{\"kty\":\"RSA\",\"e\":\"AQAB\",\"n\":\"0vx7agoebGcQSuuPiLJXZptN9nndrQmbXEps2aiAFbWhM78LhWx4cbbfAAtVT86zwu1RK7aPFFxuhDR1L6tSoc_BJECPebWKRXjBZCiFV4n3oknjhMstn64tZ_2W-5JsGY4Hc5n9yBXArwl93lqt7_RN5w6Cf0h4QyQ5v-65YGjQR0_FDW2QvzqY368QQMicAtaSqzs8KJZgnYb9c7d0zgdAZHzu6qMQvRL5hajrn1n91CbOpbISD08qNLyrdkt-bFTWhAI4vMQFh6WeZu0fM4lFd2NcRwr3XPksINHaQ-G_xBniIqbw0Ls1jF44-csFCur-kEgU8awapJzKnqDKgw\",\"alg\":\"RS256\",\"kid\":\"2011-04-29\"}",
    "NzbLsXh8uDCcd-6MNwXF4W_7noWXFZAfHkxZsRGC9Xs", "R9_OfJjSjaw8Fuum86UzK5ixTdN9bo9BaqPSiseq89DWfmqCdpSgUHus-cxDUNc8",
    "DpvEwocfn3FjeWWQjcJHzWrpKTIymKwgoL1xVgQcud48-qZDSRCr1zfWZQdHAJn_ciqXqPTSARyg-L-NyNGpVA",
    "urn:ietf:params:oauth:jwk-thumbprint:sha-256:NzbLsXh8uDCcd-6MNwXF4W_7noWXFZAfHkxZsRGC9Xs",
  ),
  (
    "{\"kty\":\"EC\",\"crv\":\"P-256\",\"x\":\"MKBCTNIcKUSDii11ySs3526iDZ8AiTo7Tu6KPAqv7D4\",\"y\":\"4Etl6SRW2YiLUrN5vfvVHuhp7x8PxltmWWlbbM4IFyM\",\"use\":\"enc\",\"kid\":\"1\"}",
    "cn-I_WNMClehiVp51i_0VpOENW1upEerA8sEam5hn-s", "bLeg0iV0lOxemYi1inZct_fpBVGT0PjmOJfkLKNQzwiVJph-qr70kbtxqtdk9pVx",
    "87wrLaz3s_FhzVDc1S8PBGMBK7SlogjruZ8x3hrvMMS28Zq4-1ugZG2qoqUcBatvWxzlCLGqHCRv4eVefHCsyg",
    "urn:ietf:params:oauth:jwk-thumbprint:sha-256:cn-I_WNMClehiVp51i_0VpOENW1upEerA8sEam5hn-s",
  ),
  (
    "{\"kty\":\"OKP\",\"crv\":\"Ed25519\",\"x\":\"11qYAYKxCrfVS_7TyWQHOg7hcvPapiMlrwIaaPcHURo\"}",
    "kPrK_qmxVWaYVA9wwBF6Iuo3vVzz7TxHCTwXBygrS4k", "ePy6LSb6I7JWK2uWQyYJQ4DBrwGE4QoxPl6INUviCtqplTLCwzo6fD9Eaw69Wvtt",
    "SfSqAgfmPYvpuNzfHCiQXi6Mr51GG78hHopngoabsV9xvLR0hcUfVCoJLfyzi08Dbnds6kmcAt23CpNV-8qLTg",
    "urn:ietf:params:oauth:jwk-thumbprint:sha-256:kPrK_qmxVWaYVA9wwBF6Iuo3vVzz7TxHCTwXBygrS4k",
  ),
  (
    "{\"kty\":\"oct\",\"k\":\"GawgguFyGrWKav7AX4VKUg\",\"alg\":\"A128KW\"}", "k1JnWRfC-5zzmL72vXIuBgTLfVROXBakS4OmGcrMCoc",
    "RWKwvfhC_aZql0lGhwOTuOYcIF3-SDe_AOe9odLrXTHbzzwFpG1XErxx8oku0UCe", "EdMfw87VZ3q_6wWykCQSEVMV_H6Nq0t7GWvcH4Mp0zn7Qaq2Myj2_DsTxeb4fT8H_ls19_bAfTH84bOg0vniFg",
    "urn:ietf:params:oauth:jwk-thumbprint:sha-256:k1JnWRfC-5zzmL72vXIuBgTLfVROXBakS4OmGcrMCoc",
  ),
]

///|
/// Effect Jwe.encrypt and Jwt.encrypt (dir, A256GCM, kid enc-1) with key, IV draw,
/// JWE token and JWT token ({sub: bob, n: 2}).
let effect_jwe_fixture : (String, String, String, String) = (
  "AQgPFh0kKzI5QEdOVVxjanF4f4aNlJuiqbC3vsXM09o", "ZWxzeoGIj5adpKuy", "eyJhbGciOiJkaXIiLCJlbmMiOiJBMjU2R0NNIiwia2lkIjoiZW5jLTEifQ..ZWxzeoGIj5adpKuy.czOOLdKAFdODog.AoslKM8APlSe26BepbH6pQ",
  "eyJhbGciOiJkaXIiLCJlbmMiOiJBMjU2R0NNIiwia2lkIjoiZW5jLTEifQ..ZWxzeoGIj5adpKuy.bXebPdPWD5uWqBP4rYkRFMsMvA.CrYlkiU6IRWut2d1zigCSw",
)

///|
/// Effect Jwt.verify outcomes at 1700000000 s (HS256, key "CRAXHiUsMzpBSE9WXWRrcnmAh46VnKOqsbi_xs3U2-I"): name,
/// token, policy, and "ok" or "fail:<tag>[:claim:reason]".
fn effect_claim_fixtures(
  clock : @Concurrent.Clock,
) -> Array[(String, String, @Jose.JwtVerifyOptions, String)] {
  [
    (
      "valid",
      "eyJhbGciOiJIUzI1NiJ9.eyJpc3MiOiJodHRwczovL2EiLCJhdWQiOiJhcGkiLCJzdWIiOiJ1IiwiZXhwIjoxNzAwMDAwMTAwLCJuYmYiOjE2OTk5OTk5MDAsImlhdCI6MTY5OTk5OTkwMH0.TWHe8dOKj2J-Rn_n0pLnDdaVcr-TXulDeYtbY6zyAOU",
      @Jose.JwtVerifyOptions::make(clock~),
      "ok",
    ),
    (
      "expired",
      "eyJhbGciOiJIUzI1NiJ9.eyJleHAiOjE3MDAwMDAwMDB9.3AvAKfCdTy__nqsjUYlA-_CDOXaQW_zG_bupuOgRyZw",
      @Jose.JwtVerifyOptions::make(clock~),
      "fail:ClaimValidationFailed:exp:expired",
    ),
    (
      "expired with leeway",
      "eyJhbGciOiJIUzI1NiJ9.eyJleHAiOjE2OTk5OTk5OTB9.K8bliSuQw4dGGqY2nU-07uzg5cJFlB5rKJfvDhMqfG8",
      @Jose.JwtVerifyOptions::make(
        clock_tolerance=@Concurrent.Duration::millis(30000L),
        clock~,
      ),
      "ok",
    ),
    (
      "exp leeway exhausted",
      "eyJhbGciOiJIUzI1NiJ9.eyJleHAiOjE2OTk5OTk5NzB9.3FrkaZGpJ4PVFTeJdYk1jylh8SoGVeg6ND0uWj3su0k",
      @Jose.JwtVerifyOptions::make(
        clock_tolerance=@Concurrent.Duration::millis(30000L),
        clock~,
      ),
      "fail:ClaimValidationFailed:exp:expired",
    ),
    (
      "nbf future",
      "eyJhbGciOiJIUzI1NiJ9.eyJuYmYiOjE3MDAwMDAwMDF9.1WSmfSE9nlqX7HOsdG4abEPg-YnZLDepxBhtQTkaGPA",
      @Jose.JwtVerifyOptions::make(clock~),
      "fail:ClaimValidationFailed:nbf:notYetValid",
    ),
    (
      "nbf leeway",
      "eyJhbGciOiJIUzI1NiJ9.eyJuYmYiOjE3MDAwMDAwMTB9.QDXCZ9u6jStRgheu4rTAuq0f3EwifzST2c69Ukrp7NU",
      @Jose.JwtVerifyOptions::make(
        clock_tolerance=@Concurrent.Duration::millis(10000L),
        clock~,
      ),
      "ok",
    ),
    (
      "exp not number",
      "eyJhbGciOiJIUzI1NiJ9.eyJleHAiOiIxNzAwMDAwMTAwIn0.y_kPWmXRFAimmi1cn7pmy90La_mhGE_uuyFe8uK64BA",
      @Jose.JwtVerifyOptions::make(clock~),
      "fail:ClaimValidationFailed:exp:invalid",
    ),
    (
      "iss missing",
      "eyJhbGciOiJIUzI1NiJ9.e30.4Ta8IuLLDVyCo_ceMwPtJOLoBb2SWBAFz3Vr04VoQF4",
      @Jose.JwtVerifyOptions::make(issuer=["https://a"], clock~),
      "fail:ClaimValidationFailed:iss:missing",
    ),
    (
      "iss mismatch",
      "eyJhbGciOiJIUzI1NiJ9.eyJpc3MiOiJodHRwczovL2IifQ.14FASx2GJhi7p7IHSOHBTc8i5C9oriC4NrkyTmw6zWk",
      @Jose.JwtVerifyOptions::make(issuer=["https://a", "https://c"], clock~),
      "fail:ClaimValidationFailed:iss:mismatch",
    ),
    (
      "iss ok list",
      "eyJhbGciOiJIUzI1NiJ9.eyJpc3MiOiJodHRwczovL2MifQ.1a7PgrSIkFajZsYn4wJQJQRhYKmfj7ys_vXPro4cbwg",
      @Jose.JwtVerifyOptions::make(issuer=["https://a", "https://c"], clock~),
      "ok",
    ),
    (
      "aud missing",
      "eyJhbGciOiJIUzI1NiJ9.e30.4Ta8IuLLDVyCo_ceMwPtJOLoBb2SWBAFz3Vr04VoQF4",
      @Jose.JwtVerifyOptions::make(audience=["api"], clock~),
      "fail:ClaimValidationFailed:aud:missing",
    ),
    (
      "aud mismatch",
      "eyJhbGciOiJIUzI1NiJ9.eyJhdWQiOlsieCIsInkiXX0.r1X4BiUKD8r9RYLqcr9jBy7aRQ_xXq4tEy81hDwvvhc",
      @Jose.JwtVerifyOptions::make(audience=["api"], clock~),
      "fail:ClaimValidationFailed:aud:mismatch",
    ),
    (
      "aud array ok",
      "eyJhbGciOiJIUzI1NiJ9.eyJhdWQiOlsieCIsImFwaSJdfQ.D11ohUXXQP53BDtQm-5t-uweQ69lM6agDguxmNPbY_o",
      @Jose.JwtVerifyOptions::make(audience=["api"], clock~),
      "ok",
    ),
    (
      "aud bad type",
      "eyJhbGciOiJIUzI1NiJ9.eyJhdWQiOjV9.ewjAfTZ3QZ3n-kUbDK5RDvdCKHThnvVOHiCMWB5ryFo",
      @Jose.JwtVerifyOptions::make(clock~),
      "fail:ClaimValidationFailed:aud:invalid",
    ),
    (
      "aud bad item",
      "eyJhbGciOiJIUzI1NiJ9.eyJhdWQiOlsieCIsNV19.GUAS1hvhSgfsGNJQc53sNeynHdGV_dIq1zK6xH9D3l4",
      @Jose.JwtVerifyOptions::make(clock~),
      "fail:ClaimValidationFailed:aud:invalid",
    ),
    (
      "sub mismatch",
      "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJ2In0.wzA5ybFxtKZ9TwSYJ_Elwtw7oAmHtU9L0QTMmMnaLGY",
      @Jose.JwtVerifyOptions::make(subject="u", clock~),
      "fail:ClaimValidationFailed:sub:mismatch",
    ),
    (
      "sub missing",
      "eyJhbGciOiJIUzI1NiJ9.e30.4Ta8IuLLDVyCo_ceMwPtJOLoBb2SWBAFz3Vr04VoQF4",
      @Jose.JwtVerifyOptions::make(subject="u", clock~),
      "fail:ClaimValidationFailed:sub:missing",
    ),
    (
      "iss bad type",
      "eyJhbGciOiJIUzI1NiJ9.eyJpc3MiOjF9.BJ8FYQPwcHDtA1pIk_sqkQR3NKqj6d3P_DGXwqld2UU",
      @Jose.JwtVerifyOptions::make(clock~),
      "fail:ClaimValidationFailed:iss:invalid",
    ),
    (
      "jti required",
      "eyJhbGciOiJIUzI1NiJ9.e30.4Ta8IuLLDVyCo_ceMwPtJOLoBb2SWBAFz3Vr04VoQF4",
      @Jose.JwtVerifyOptions::make(required_claims=[Jti], clock~),
      "fail:ClaimValidationFailed:jti:missing",
    ),
    (
      "jti bad",
      "eyJhbGciOiJIUzI1NiJ9.eyJqdGkiOjd9.8k-b9uQEFzSy3Ev4trkXv9vwCUUbxlq8MVyGWi2P5xU",
      @Jose.JwtVerifyOptions::make(clock~),
      "fail:ClaimValidationFailed:jti:invalid",
    ),
    (
      "max age missing iat",
      "eyJhbGciOiJIUzI1NiJ9.e30.4Ta8IuLLDVyCo_ceMwPtJOLoBb2SWBAFz3Vr04VoQF4",
      @Jose.JwtVerifyOptions::make(
        max_token_age=@Concurrent.Duration::millis(60000L),
        clock~,
      ),
      "fail:ClaimValidationFailed:iat:missing",
    ),
    (
      "max age too old",
      "eyJhbGciOiJIUzI1NiJ9.eyJpYXQiOjE2OTk5OTk5MDB9.E9F6RLV6UbGVICEiduNoI2ksy0foUhFnif2X9Bswjr8",
      @Jose.JwtVerifyOptions::make(
        max_token_age=@Concurrent.Duration::millis(60000L),
        clock~,
      ),
      "fail:ClaimValidationFailed:iat:tooOld",
    ),
    (
      "max age ok",
      "eyJhbGciOiJIUzI1NiJ9.eyJpYXQiOjE2OTk5OTk5NTB9.mN8idbf7N3ULVxOvmh9Z2Q2TAi46kT_R-lVykpuqxAw",
      @Jose.JwtVerifyOptions::make(
        max_token_age=@Concurrent.Duration::millis(60000L),
        clock~,
      ),
      "ok",
    ),
    (
      "iat future",
      "eyJhbGciOiJIUzI1NiJ9.eyJpYXQiOjE3MDAwMDAwMDV9.as4S8Frs-LP25k1clqpkuuRF4Q7-s2qMinCMjEk-5j0",
      @Jose.JwtVerifyOptions::make(
        max_token_age=@Concurrent.Duration::millis(60000L),
        clock~,
      ),
      "fail:ClaimValidationFailed:iat:future",
    ),
    (
      "iat future no max age",
      "eyJhbGciOiJIUzI1NiJ9.eyJpYXQiOjE3MDAwMDAwMDV9.as4S8Frs-LP25k1clqpkuuRF4Q7-s2qMinCMjEk-5j0",
      @Jose.JwtVerifyOptions::make(clock~),
      "ok",
    ),
    (
      "typ ok",
      "eyJhbGciOiJIUzI1NiIsInR5cCI6ImF0K2p3dCJ9.e30.46SGRCtNry_qWd6LjSWF3wwKNCzMGP99cAg_y1Qd75A",
      @Jose.JwtVerifyOptions::make(typ="application/AT+JWT", clock~),
      "ok",
    ),
    (
      "typ mismatch",
      "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.e30.DHHKWRc4UpGkTWHswvYPlOCIHwVWuiQ4rPK8ryDXR3g",
      @Jose.JwtVerifyOptions::make(typ="at+jwt", clock~),
      "fail:ClaimValidationFailed:typ:mismatch",
    ),
    (
      "typ missing",
      "eyJhbGciOiJIUzI1NiJ9.e30.4Ta8IuLLDVyCo_ceMwPtJOLoBb2SWBAFz3Vr04VoQF4",
      @Jose.JwtVerifyOptions::make(typ="JWT", clock~),
      "fail:ClaimValidationFailed:typ:mismatch",
    ),
    (
      "exp required",
      "eyJhbGciOiJIUzI1NiJ9.e30.4Ta8IuLLDVyCo_ceMwPtJOLoBb2SWBAFz3Vr04VoQF4",
      @Jose.JwtVerifyOptions::make(required_claims=[Exp], clock~),
      "fail:ClaimValidationFailed:exp:missing",
    ),
  ]
}

///|
let effect_claim_key : String = "CRAXHiUsMzpBSE9WXWRrcnmAh46VnKOqsbi_xs3U2-I"
