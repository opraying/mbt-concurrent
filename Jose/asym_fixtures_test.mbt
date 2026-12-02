// Asymmetric JOSE fixtures. RFC values are extracted from the RFC texts with
// Node and checked against the `jose` npm package (6.2.18); the npm and Effect
// tokens were produced by those libraries with the keys below, and the MoonBit
// tokens were produced by this package and verified or decrypted by both.

///|
/// RFC 7520 Figure 2: P-521 private key.
let rfc_asym_r20_ec521_priv : String = "{\"kty\":\"EC\",\"kid\":\"bilbo.baggins@hobbiton.example\",\"use\":\"sig\",\"crv\":\"P-521\",\"x\":\"AHKZLLOsCOzz5cY97ewNUajB957y-C-U88c3v13nmGZx6sYl_oJXu9A5RkTKqjqvjyekWF-7ytDyRXYgCF5cj0Kt\",\"y\":\"AdymlHvOiLxXkEhayXQnNCvDX4h9htZaCJN34kfmC6pV5OhQHiraVySsUdaQkAgDPrwQrJmbnX9cwlGfP-HqHZR1\",\"d\":\"AAhRON2r9cqXX1hg-RoI6R1tX5p2rUAYdmpHZoC1XNM56KtscrX6zbKipQrCW9CGZH3T4ubpnoTKLDYJ_fF3_rJt\"}"

///|
/// RFC 7520 Figure 4: RSA 2048-bit private key.
let rfc_asym_r20_rsa_priv : String = "{\"kty\":\"RSA\",\"kid\":\"bilbo.baggins@hobbiton.example\",\"use\":\"sig\",\"n\":\"n4EPtAOCc9AlkeQHPzHStgAbgs7bTZLwUBZdR8_KuKPEHLd4rHVTeT-O-XV2jRojdNhxJWTDvNd7nqQ0VEiZQHz_AJmSCpMaJMRBSFKrKb2wqVwGU_NsYOYL-QtiWN2lbzcEe6XC0dApr5ydQLrHqkHHig3RBordaZ6Aj-oBHqFEHYpPe7Tpe-OfVfHd1E6cS6M1FZcD1NNLYD5lFHpPI9bTwJlsde3uhGqC0ZCuEHg8lhzwOHrtIQbS0FVbb9k3-tVTU4fg_3L_vniUFAKwuCLqKnS2BYwdq_mzSnbLY7h_qixoR7jig3__kRhuaxwUkRz5iaiQkqgc5gHdrNP5zw\",\"e\":\"AQAB\",\"d\":\"bWUC9B-EFRIo8kpGfh0ZuyGPvMNKvYWNtB_ikiH9k20eT-O1q_I78eiZkpXxXQ0UTEs2LsNRS-8uJbvQ-A1irkwMSMkK1J3XTGgdrhCku9gRldY7sNA_AKZGh-Q661_42rINLRCe8W-nZ34ui_qOfkLnK9QWDDqpaIsA-bMwWWSDFu2MUBYwkHTMEzLYGqOe04noqeq1hExBTHBOBdkMXiuFhUq1BU6l-DqEiWxqg82sXt2h-LMnT3046AOYJoRioz75tSUQfGCshWTBnP5uDjd18kKhyv07lhfSJdrPdM5Plyl21hsFf4L_mHCuoFau7gdsPfHPxxjVOcOpBrQzwQ\",\"p\":\"3Slxg_DwTXJcb6095RoXygQCAZ5RnAvZlno1yhHtnUex_fp7AZ_9nRaO7HX_-SFfGQeutao2TDjDAWU4Vupk8rw9JR0AzZ0N2fvuIAmr_WCsmGpeNqQnev1T7IyEsnh8UMt-n5CafhkikzhEsrmndH6LxOrvRJlsPp6Zv8bUq0k\",\"q\":\"uKE2dh-cTf6ERF4k4e_jy78GfPYUIaUyoSSJuBzp3Cubk3OCqs6grT8bR_cu0Dm1MZwWmtdqDyI95HrUeq3MP15vMMON8lHTeZu2lmKvwqW7anV5UzhM1iZ7z4yMkuUwFWoBvyY898EXvRD-hdqRxHlSqAZ192zB3pVFJ0s7pFc\",\"dp\":\"B8PVvXkvJrj2L-GYQ7v3y9r6Kw5g9SahXBwsWUzp19TVlgI-YV85q1NIb1rxQtD-IsXXR3-TanevuRPRt5OBOdiMGQp8pbt26gljYfKU_E9xn-RULHz0-ed9E9gXLKD4VGngpz-PfQ_q29pk5xWHoJp009Qf1HvChixRX59ehik\",\"dq\":\"CLDmDGduhylc9o7r84rEUVn7pzQ6PF83Y-iBZx5NT-TpnOZKF1pErAMVeKzFEl41DlHHqqBLSM0W1sOFbwTxYWZDm6sI6og5iTbwQGIC3gnJKbi_7k_vJgGHwHxgPaX2PnvP-zyEkDERuf-ry4c_Z11Cq9AqC2yeL6kdKT1cYF8\",\"qi\":\"3PiqvXQN0zwMeE-sBvZgi289XP9XCQF3VWqPzMKnIgQp7_Tugo6-NZBKCQsMf3HaEGBjTVJs_jcK8-TRXvaKe-7ZMaQj8VfBdYkssbu0NKDDhjJ-GtiseaDVWt7dcH0cfwxgFUHpQh7FoCrjFJ6h6ZEpMF6xmujs4qMpPz8aaI4\"}"

///|
/// RFC 7520 Figure 7: payload.
let rfc_asym_r20_payload : String = "It’s a dangerous business, Frodo, going out your door. You step onto the road, and if you don't keep your feet, there’s no knowing where you might be swept off to."

///|
/// RFC 7520 Figure 13 (4.1 RS256 compact).
let rfc_asym_r20_rs256 : String = "eyJhbGciOiJSUzI1NiIsImtpZCI6ImJpbGJvLmJhZ2dpbnNAaG9iYml0b24uZXhhbXBsZSJ9.SXTigJlzIGEgZGFuZ2Vyb3VzIGJ1c2luZXNzLCBGcm9kbywgZ29pbmcgb3V0IHlvdXIgZG9vci4gWW91IHN0ZXAgb250byB0aGUgcm9hZCwgYW5kIGlmIHlvdSBkb24ndCBrZWVwIHlvdXIgZmVldCwgdGhlcmXigJlzIG5vIGtub3dpbmcgd2hlcmUgeW91IG1pZ2h0IGJlIHN3ZXB0IG9mZiB0by4.MRjdkly7_-oTPTS3AXP41iQIGKa80A0ZmTuV5MEaHoxnW2e5CZ5NlKtainoFmKZopdHM1O2U4mwzJdQx996ivp83xuglII7PNDi84wnB-BDkoBwA78185hX-Es4JIwmDLJK3lfWRa-XtL0RnltuYv746iYTh_qHRD68BNt1uSNCrUCTJDt5aAE6x8wW1Kt9eRo4QPocSadnHXFxnt8Is9UzpERV0ePPQdLuW3IS_de3xyIrDaLGdjluPxUAhb6L2aXic1U12podGU0KLUQSE_oI-ZnmKJ3F4uOZDnd6QZWJushZ41Axf_fcIe8u9ipH84ogoree7vjbU5y18kDquDg"

///|
/// RFC 7520 Figure 20 (4.2 PS384 compact).
let rfc_asym_r20_ps384 : String = "eyJhbGciOiJQUzM4NCIsImtpZCI6ImJpbGJvLmJhZ2dpbnNAaG9iYml0b24uZXhhbXBsZSJ9.SXTigJlzIGEgZGFuZ2Vyb3VzIGJ1c2luZXNzLCBGcm9kbywgZ29pbmcgb3V0IHlvdXIgZG9vci4gWW91IHN0ZXAgb250byB0aGUgcm9hZCwgYW5kIGlmIHlvdSBkb24ndCBrZWVwIHlvdXIgZmVldCwgdGhlcmXigJlzIG5vIGtub3dpbmcgd2hlcmUgeW91IG1pZ2h0IGJlIHN3ZXB0IG9mZiB0by4.cu22eBqkYDKgIlTpzDXGvaFfz6WGoz7fUDcfT0kkOy42miAh2qyBzk1xEsnk2IpN6-tPid6VrklHkqsGqDqHCdP6O8TTB5dDDItllVo6_1OLPpcbUrhiUSMxbbXUvdvWXzg-UD8biiReQFlfz28zGWVsdiNAUf8ZnyPEgVFn442ZdNqiVJRmBqrYRXe8P_ijQ7p8Vdz0TTrxUeT3lm8d9shnr2lfJT8ImUjvAA2Xez2Mlp8cBE5awDzT0qI0n6uiP1aCN_2_jLAeQTlqRHtfa64QQSUmFAAjVKPbByi7xho0uTOcbH510a6GYmJUAfmWjwZ6oD4ifKo8DYM-X72Eaw"

///|
/// RFC 7520 Figure 27 (4.3 ES512 compact).
let rfc_asym_r20_es512 : String = "eyJhbGciOiJFUzUxMiIsImtpZCI6ImJpbGJvLmJhZ2dpbnNAaG9iYml0b24uZXhhbXBsZSJ9.SXTigJlzIGEgZGFuZ2Vyb3VzIGJ1c2luZXNzLCBGcm9kbywgZ29pbmcgb3V0IHlvdXIgZG9vci4gWW91IHN0ZXAgb250byB0aGUgcm9hZCwgYW5kIGlmIHlvdSBkb24ndCBrZWVwIHlvdXIgZmVldCwgdGhlcmXigJlzIG5vIGtub3dpbmcgd2hlcmUgeW91IG1pZ2h0IGJlIHN3ZXB0IG9mZiB0by4.AE_R_YZCChjn4791jSQCrdPZCNYqHXCTZH0-JZGYNlaAjP2kqaluUIIUnC9qvbu9Plon7KRTzoNEuT4Va2cmL1eJAQy3mtPBu_u_sDDyYjnAMDxXPn7XrT0lw-kvAD890jl8e2puQens_IEKBpHABlsbEPX6sFY8OcGDqoRuBomu9xQ2"

///|
/// RFC 7520 Figure 84: RSA 4096-bit private key.
let rfc_asym_r20_rsa4096_priv : String = "{\"kty\":\"RSA\",\"kid\":\"samwise.gamgee@hobbiton.example\",\"use\":\"enc\",\"n\":\"wbdxI55VaanZXPY29Lg5hdmv2XhvqAhoxUkanfzf2-5zVUxa6prHRrI4pP1AhoqJRlZfYtWWd5mmHRG2pAHIlh0ySJ9wi0BioZBl1XP2e-C-FyXJGcTy0HdKQWlrfhTm42EW7Vv04r4gfao6uxjLGwfpGrZLarohiWCPnkNrg71S2CuNZSQBIPGjXfkmIy2tl_VWgGnL22GplyXj5YlBLdxXp3XeStsqo571utNfoUTU8E4qdzJ3U1DItoVkPGsMwlmmnJiwA7sXRItBCivR4M5qnZtdw-7v4WuR4779ubDuJ5nalMv2S66-RPcnFAzWSKxtBDnFJJDGIUe7Tzizjg1nms0Xq_yPub_UOlWn0ec85FCft1hACpWG8schrOBeNqHBODFskYpUc2LC5JA2TaPF2dA67dg1TTsC_FupfQ2kNGcE1LgprxKHcVWYQb86B-HozjHZcqtauBzFNV5tbTuB-TpkcvJfNcFLlH3b8mb-H_ox35FjqBSAjLKyoeqfKTpVjvXhd09knwgJf6VKq6UC418_TOljMVfFTWXUxlnfhOOnzW6HSSzD1c9WrCuVzsUMv54szidQ9wf1cYWf3g5qFDxDQKis99gcDaiCAwM3yEBIzuNeeCa5dartHDb1xEB_HcHSeYbghbMjGfasvKn0aZRsnTyC0xhWBlsolZE\",\"e\":\"AQAB\",\"alg\":\"RSA-OAEP\",\"d\":\"n7fzJc3_WG59VEOBTkayzuSMM780OJQuZjN_KbH8lOZG25ZoA7T4Bxcc0xQn5oZE5uSCIwg91oCt0JvxPcpmqzaJZg1nirjcWZ-oBtVk7gCAWq-B3qhfF3izlbkosrzjHajIcY33HBhsy4_WerrXg4MDNE4HYojy68TcxT2LYQRxUOCf5TtJXvM8olexlSGtVnQnDRutxEUCwiewfmmrfveEogLx9EA-KMgAjTiISXxqIXQhWUQX1G7v_mV_Hr2YuImYcNcHkRvp9E7ook0876DhkO8v4UOZLwA1OlUX98mkoqwc58A_Y2lBYbVx1_s5lpPsEqbbH-nqIjh1fL0gdNfihLxnclWtW7pCztLnImZAyeCWAG7ZIfv-Rn9fLIv9jZ6r7r-MSH9sqbuziHN2grGjD_jfRluMHa0l84fFKl6bcqN1JWxPVhzNZo01yDF-1LiQnqUYSepPf6X3a2SOdkqBRiquE6EvLuSYIDpJq3jDIsgoL8Mo1LoomgiJxUwL_GWEOGu28gplyzm-9Q0U0nyhEf1uhSR8aJAQWAiFImWH5W_IQT9I7-yrindr_2fWQ_i1UgMsGzA7aOGzZfPljRy6z-tY_KuBG00-28S_aWvjyUc-Alp8AUyKjBZ-7CWH32fGWK48j1t-zomrwjL_mnhsPbGs0c9WsWgRzI-K8gE\",\"p\":\"7_2v3OQZzlPFcHyYfLABQ3XP85Es4hCdwCkbDeltaUXgVy9l9etKghvM4hRkOvbb01kYVuLFmxIkCDtpi-zLCYAdXKrAK3PtSbtzld_XZ9nlsYa_QZWpXB_IrtFjVfdKUdMz94pHUhFGFj7nr6NNxfpiHSHWFE1zD_AC3mY46J961Y2LRnreVwAGNw53p07Db8yD_92pDa97vqcZOdgtybH9q6uma-RFNhO1AoiJhYZj69hjmMRXx-x56HO9cnXNbmzNSCFCKnQmn4GQLmRj9sfbZRqL94bbtE4_e0Zrpo8RNo8vxRLqQNwIy85fc6BRgBJomt8QdQvIgPgWCv5HoQ\",\"q\":\"zqOHk1P6WN_rHuM7ZF1cXH0x6RuOHq67WuHiSknqQeefGBA9PWs6ZyKQCO-O6mKXtcgE8_Q_hA2kMRcKOcvHil1hqMCNSXlflM7WPRPZu2qCDcqssd_uMbP-DqYthH_EzwL9KnYoH7JQFxxmcv5An8oXUtTwk4knKjkIYGRuUwfQTus0w1NfjFAyxOOiAQ37ussIcE6C6ZSsM3n41UlbJ7TCqewzVJaPJN5cxjySPZPD3Vp01a9YgAD6a3IIaKJdIxJS1ImnfPevSJQBE79-EXe2kSwVgOzvt-gsmM29QQ8veHy4uAqca5dZzMs7hkkHtw1z0jHV90epQJJlXXnH8Q\",\"dp\":\"19oDkBh1AXelMIxQFm2zZTqUhAzCIr4xNIGEPNoDt1jK83_FJA-xnx5kA7-1erdHdms_Ef67HsONNv5A60JaR7w8LHnDiBGnjdaUmmuO8XAxQJ_ia5mxjxNjS6E2yD44USo2JmHvzeeNczq25elqbTPLhUpGo1IZuG72FZQ5gTjXoTXC2-xtCDEUZfaUNh4IeAipfLugbpe0JAFlFfrTDAMUFpC3iXjxqzbEanflwPvj6V9iDSgjj8SozSM0dLtxvu0LIeIQAeEgT_yXcrKGmpKdSO08kLBx8VUjkbv_3Pn20Gyu2YEuwpFlM_H1NikuxJNKFGmnAq9LcnwwT0jvoQ\",\"dq\":\"S6p59KrlmzGzaQYQM3o0XfHCGvfqHLYjCO557HYQf72O9kLMCfd_1VBEqeD-1jjwELKDjck8kOBl5UvohK1oDfSP1DleAy-cnmL29DqWmhgwM1ip0CCNmkmsmDSlqkUXDi6sAaZuntyukyflI-qSQ3C_BafPyFaKrt1fgdyEwYa08pESKwwWisy7KnmoUvaJ3SaHmohFS78TJ25cfc10wZ9hQNOrIChZlkiOdFCtxDqdmCqNacnhgE3bZQjGp3n83ODSz9zwJcSUvODlXBPc2AycH6Ci5yjbxt4Ppox_5pjm6xnQkiPgj01GpsUssMmBN7iHVsrE7N2iznBNCeOUIQ\",\"qi\":\"FZhClBMywVVjnuUud-05qd5CYU0dK79akAgy9oX6RX6I3IIIPckCciRrokxglZn-omAY5CnCe4KdrnjFOT5YUZE7G_Pg44XgCXaarLQf4hl80oPEf6-jJ5Iy6wPRx7G2e8qLxnh9cOdf-kRqgOS3F48Ucvw3ma5V6KGMwQqWFeV31XtZ8l5cVI-I3NzBS7qltpUVgz2Ju021eyc7IlqgzR98qKONl27DuEES0aK0WE97jnsyO27Yp88Wa2RiBrEocM89QZI1seJiGDizHRUP4UZxw9zsXww46wy0P6f9grnYp7t8LkyDDk8eoI4KX6SNMNVcyVS9IWjlq8EzqZEKIA\"}"

///|
/// RFC 7520 Figure 92 (5.2 RSA-OAEP / A256GCM).
let rfc_asym_r20_oaep : String = "eyJhbGciOiJSU0EtT0FFUCIsImtpZCI6InNhbXdpc2UuZ2FtZ2VlQGhvYmJpdG9uLmV4YW1wbGUiLCJlbmMiOiJBMjU2R0NNIn0.rT99rwrBTbTI7IJM8fU3Eli7226HEB7IchCxNuh7lCiud48LxeolRdtFF4nzQibeYOl5S_PJsAXZwSXtDePz9hk-BbtsTBqC2UsPOdwjC9NhNupNNu9uHIVftDyucvI6hvALeZ6OGnhNV4v1zx2k7O1D89mAzfw-_kT3tkuorpDU-CpBENfIHX1Q58-Aad3FzMuo3Fn9buEP2yXakLXYa15BUXQsupM4A1GD4_H4Bd7V3u9h8Gkg8BpxKdUV9ScfJQTcYm6eJEBz3aSwIaK4T3-dwWpuBOhROQXBosJzS1asnuHtVMt2pKIIfux5BC6huIvmY7kzV7W7aIUrpYm_3H4zYvyMeq5pGqFmW2k8zpO878TRlZx7pZfPYDSXZyS0CfKKkMozT_qiCwZTSz4duYnt8hS4Z9sGthXn9uDqd6wycMagnQfOTs_lycTWmY-aqWVDKhjYNRf03NiwRtb5BE-tOdFwCASQj3uuAgPGrO2AWBe38UjQb0lvXn1SpyvYZ3WFc7WOJYaTa7A8DRn6MC6T-xDmMuxC0G7S2rscw5lQQU06MvZTlFOt0UvfuKBa03cxA_nIBIhLMjY2kOTxQMmpDPTr6Cbo8aKaOnx6ASE5Jx9paBpnNmOOKH35j_QlrQhDWUN6A2Gg8iFayJ69xDEdHAVCGRzN3woEI2ozDRs.-nBoKLH0YkLZPSI9.o4k2cnGN8rSSw3IDo1YuySkqeS_t2m1GXklSgqBdpACm6UJuJowOHC5ytjqYgRL-I-soPlwqMUf4UgRWWeaOGNw6vGW-xyM01lTYxrXfVzIIaRdhYtEMRBvBWbEwP7ua1DRfvaOjgZv6Ifa3brcAM64d8p5lhhNcizPersuhw5f-pGYzseva-TUaL8iWnctc-sSwy7SQmRkfhDjwbz0fz6kFovEgj64X1I5s7E6GLp5fnbYGLa1QUiML7Cc2GxgvI7zqWo0YIEc7aCflLG1-8BboVWFdZKLK9vNoycrYHumwzKluLWEbSVmaPpOslY2n525DxDfWaVFUfKQxMF56vn4B9QMpWAbnypNimbM8zVOw.UCGiqJxhBI3IFVdPalHHvA"

///|
/// RFC 7520 Figure 108: P-384 private key.
let rfc_asym_r20_ec384_priv : String = "{\"kty\":\"EC\",\"kid\":\"peregrin.took@tuckborough.example\",\"use\":\"enc\",\"crv\":\"P-384\",\"x\":\"YU4rRUzdmVqmRtWOs2OpDE_T5fsNIodcG8G5FWPrTPMyxpzsSOGaQLpe2FpxBmu2\",\"y\":\"A8-yxCHxkfBz3hKZfI1jUYMjUhsEveZ9THuwFjH2sCNdtksRJU7D5-SkgaFL1ETP\",\"d\":\"iTx2pk7wW-GqJkHcEkFQb2EFyYcO7RugmaW3mRrQVAOUiPommT0IdnYK2xDlZh-j\"}"

///|
/// RFC 7520 Figure 117 (5.4 ECDH-ES+A128KW / A128GCM).
let rfc_asym_r20_ecdh_kw : String = "eyJhbGciOiJFQ0RILUVTK0ExMjhLVyIsImtpZCI6InBlcmVncmluLnRvb2tAdHVja2Jvcm91Z2guZXhhbXBsZSIsImVwayI6eyJrdHkiOiJFQyIsImNydiI6IlAtMzg0IiwieCI6InVCbzRrSFB3Nmtiang1bDB4b3dyZF9vWXpCbWF6LUdLRlp1NHhBRkZrYllpV2d1dEVLNml1RURzUTZ3TmROZzMiLCJ5Ijoic3AzcDVTR2haVkMyZmFYdW1JLWU5SlUyTW84S3BvWXJGRHI1eVBOVnRXNFBnRXdaT3lRVEEtSmRhWTh0YjdFMCJ9LCJlbmMiOiJBMTI4R0NNIn0.0DJjBXri_kBcC46IkU5_Jk9BqaQeHdv2.mH-G2zVqgztUtnW_.tkZuOO9h95OgHJmkkrfLBisku8rGf6nzVxhRM3sVOhXgz5NJ76oID7lpnAi_cPWJRCjSpAaUZ5dOR3Spy7QuEkmKx8-3RCMhSYMzsXaEwDdXta9Mn5B7cCBoJKB0IgEnj_qfo1hIi-uEkUpOZ8aLTZGHfpl05jMwbKkTe2yK3mjF6SBAsgicQDVCkcY9BLluzx1RmC3ORXaM0JaHPB93YcdSDGgpgBWMVrNU1ErkjcMqMoT_wtCex3w03XdLkjXIuEr2hWgeP-nkUZTPU9EoGSPj6fAS-bSz87RCPrxZdj_iVyC6QWcqAu07WNhjzJEPc4jVntRJ6K53NgPQ5p99l3Z408OUqj4ioYezbS6vTPlQ.WuGzxmcreYjpHGJoa17EBg"

///|
/// RFC 7520 Figure 120: P-256 private key.
let rfc_asym_r20_ec256_priv : String = "{\"kty\":\"EC\",\"kid\":\"meriadoc.brandybuck@buckland.example\",\"use\":\"enc\",\"crv\":\"P-256\",\"x\":\"Ze2loSV3wrroKUN_4zhwGhCqo3Xhu1td4QjeQ5wIVR0\",\"y\":\"HlLtdXARY_f55A3fnzQbPcm6hgr34Mp8p-nuzQCE0Zw\",\"d\":\"r_kHyZ-a06rmxM3yESK84r1otSg-aQcVStkRhA-iCM8\"}"

///|
/// RFC 7520 Figure 128 (5.5 ECDH-ES / A128CBC-HS256).
let rfc_asym_r20_ecdh : String = "eyJhbGciOiJFQ0RILUVTIiwia2lkIjoibWVyaWFkb2MuYnJhbmR5YnVja0BidWNrbGFuZC5leGFtcGxlIiwiZXBrIjp7Imt0eSI6IkVDIiwiY3J2IjoiUC0yNTYiLCJ4IjoibVBVS1RfYkFXR0hJaGcwVHBqanFWc1AxclhXUXVfdndWT0hIdE5rZFlvQSIsInkiOiI4QlFBc0ltR2VBUzQ2ZnlXdzVNaFlmR1RUMElqQnBGdzJTUzM0RHY0SXJzIn0sImVuYyI6IkExMjhDQkMtSFMyNTYifQ..yc9N8v5sYyv3iGQT926IUg.BoDlwPnTypYq-ivjmQvAYJLb5Q6l-F3LIgQomlz87yW4OPKbWE1zSTEFjDfhU9IPIOSA9Bml4m7iDFwA-1ZXvHteLDtw4R1XRGMEsDIqAYtskTTmzmzNa-_q4F_evAPUmwlO-ZG45Mnq4uhM1fm_D9rBtWolqZSF3xGNNkpOMQKF1Cl8i8wjzRli7-IXgyirlKQsbhhqRzkv8IcY6aHl24j03C-AR2le1r7URUhArM79BY8soZU0lzwI-sD5PZ3l4NDCCei9XkoIAfsXJWmySPoeRb2Ni5UZL4mYpvKDiwmyzGd65KqVw7MsFfI_K767G9C9Azp73gKZD0DyUn1mn0WW5LmyX_yJ-3AROq8p1WZBfG-ZyJ6195_JGG2m9Csg.WCCkNa-x4BeB9hIDIfFuhg"

///|
/// RFC 7515 A.2.1 RSA key.
let rfc_asym_a2_key : String = "{\"kty\":\"RSA\",\"n\":\"ofgWCuLjybRlzo0tZWJjNiuSfb4p4fAkd_wWJcyQoTbji9k0l8W26mPddxHmfHQp-Vaw-4qPCJrcS2mJPMEzP1Pt0Bm4d4QlL-yRT-SFd2lZS-pCgNMsD1W_YpRPEwOWvG6b32690r2jZ47soMZo9wGzjb_7OMg0LOL-bSf63kpaSHSXndS5z5rexMdbBYUsLA9e-KXBdQOS-UTo7WTBEMa2R2CapHg665xsmtdVMTBQY4uDZlxvb3qCo5ZwKh9kG4LT6_I5IhlJH7aGhyxXFvUK-DWNmoudF8NAco9_h9iaGNj8q2ethFkMLs91kzk2PAcDTW9gb54h4FRWyuXpoQ\",\"e\":\"AQAB\",\"d\":\"Eq5xpGnNCivDflJsRQBXHx1hdR1k6Ulwe2JZD50LpXyWPEAeP88vLNO97IjlA7_GQ5sLKMgvfTeXZx9SE-7YwVol2NXOoAJe46sui395IW_GO-pWJ1O0BkTGoVEn2bKVRUCgu-GjBVaYLU6f3l9kJfFNS3E0QbVdxzubSu3Mkqzjkn439X0M_V51gfpRLI9JYanrC4D4qAdGcopV_0ZHHzQlBjudU2QvXt4ehNYTCBr6XCLQUShb1juUO1ZdiYoFaFQT5Tw8bGUl_x_jTj3ccPDVZFD9pIuhLhBOneufuBiB4cS98l2SR_RQyGWSeWjnczT0QU91p1DhOVRuOopznQ\",\"p\":\"4BzEEOtIpmVdVEZNCqS7baC4crd0pqnRH_5IB3jw3bcxGn6QLvnEtfdUdiYrqBdss1l58BQ3KhooKeQTa9AB0Hw_Py5PJdTJNPY8cQn7ouZ2KKDcmnPGBY5t7yLc1QlQ5xHdwW1VhvKn-nXqhJTBgIPgtldC-KDV5z-y2XDwGUc\",\"q\":\"uQPEfgmVtjL0Uyyx88GZFF1fOunH3-7cepKmtH4pxhtCoHqpWmT8YAmZxaewHgHAjLYsp1ZSe7zFYHj7C6ul7TjeLQeZD_YwD66t62wDmpe_HlB-TnBA-njbglfIsRLtXlnDzQkv5dTltRJ11BKBBypeeF6689rjcJIDEz9RWdc\",\"dp\":\"BwKfV3Akq5_MFZDFZCnW-wzl-CCo83WoZvnLQwCTeDv8uzluRSnm71I3QCLdhrqE2e9YkxvuxdBfpT_PI7Yz-FOKnu1R6HsJeDCjn12Sk3vmAktV2zb34MCdy7cpdTh_YVr7tss2u6vneTwrA86rZtu5Mbr1C1XsmvkxHQAdYo0\",\"dq\":\"h_96-mK1R_7glhsum81dZxjTnYynPbZpHziZjeeHcXYsXaaMwkOlODsWa7I9xXDoRwbKgB719rrmI2oKr6N3Do9U0ajaHF-NKJnwgjMd2w9cjz3_-kyNlxAr2v4IKhGNpmM5iIgOS1VZnOZ68m6_pbLBSp3nssTdlqvd0tIiTHU\",\"qi\":\"IYd7DHOhrWvxkwPQsRM2tOgrjbcrfvtQJipd-DlcxyVuuM9sQLdgjVk2oy26F0EmpScGLq2MowX7fhd_QJQ3ydy5cY7YIBi87w93IKLEdfnbJtoOPLUW0ITrJReOgo1cq9SbsxYawBgfp_gh6A5603k2-ZQwVK0JKSHuLFkuQ3U\"}"

///|
/// RFC 7515 A.2 RS256 token.
let rfc_asym_a2_token : String = "eyJhbGciOiJSUzI1NiJ9.eyJpc3MiOiJqb2UiLA0KICJleHAiOjEzMDA4MTkzODAsDQogImh0dHA6Ly9leGFtcGxlLmNvbS9pc19yb290Ijp0cnVlfQ.cC4hiUPoj9Eetdgtv3hF80EGrhuB__dzERat0XF9g2VtQgr9PJbu3XOiZj5RZmh7AAuHIm4Bh-0Qc_lF5YKt_O8W2Fp5jujGbds9uJdbF9CUAr7t1dnZcAcQjbKBYNX4BAynRFdiuB--f_nZLgrnbyTyWzO75vRK5h6xBArLIARNPvkSjtQBMHlb1L07Qe7K0GarZRmB_eSN9383LcOLn6_dO--xi12jzDwusC-eOkHWEsqtFZESc6BfI7noOPqvhJ1phCnvWh6IeYI2w9QOYEUipUTI8np6LbgGY9Fs98rqVt5AXLIhWkWywlVmtVrBp0igcN_IoypGlUPQGe77Rw"

///|
/// RFC 7515 A.3.1 P-256 key.
let rfc_asym_a3_key : String = "{\"kty\":\"EC\",\"crv\":\"P-256\",\"x\":\"f83OJ3D2xF1Bg8vub9tLe1gHMzV76e8Tus9uPHvRVEU\",\"y\":\"x_FEzRu9m36HLN_tue659LNpXW6pCyStikYjKIWI5a0\",\"d\":\"jpsQnnGQmL-YBIffH1136cspYG6-0iY7X1fCE9-E9LI\"}"

///|
/// RFC 7515 A.3 ES256 token.
let rfc_asym_a3_token : String = "eyJhbGciOiJFUzI1NiJ9.eyJpc3MiOiJqb2UiLA0KICJleHAiOjEzMDA4MTkzODAsDQogImh0dHA6Ly9leGFtcGxlLmNvbS9pc19yb290Ijp0cnVlfQ.DtEhU3ljbEg8L38VWAfUAqOyKAM6-Xx-F4GawxaepmXFCgfTjDxw5djxLa8ISlSApmWQxfKTUJqPP3-Kg6NU1Q"

///|
/// RFC 7515 A.4.1 P-521 key.
let rfc_asym_a4_key : String = "{\"kty\":\"EC\",\"crv\":\"P-521\",\"x\":\"AekpBQ8ST8a8VcfVOTNl353vSrDCLLJXmPk06wTjxrrjcBpXp5EOnYG_NjFZ6OvLFV1jSfS9tsz4qUxcWceqwQGk\",\"y\":\"ADSmRA43Z1DSNx_RvcLI87cdL07l6jQyyBXMoxVg_l2Th-x3S1WDhjDly79ajL4Kkd0AZMaZmh9ubmf63e3kyMj2\",\"d\":\"AY5pb7A0UFiB3RELSD64fTLOSV_jazdF7fLYyuTw8lOfRhWg6Y6rUrPAxerEzgdRhajnu0ferB0d53vM9mE15j2C\"}"

///|
/// RFC 7515 A.4 ES512 token.
let rfc_asym_a4_token : String = "eyJhbGciOiJFUzUxMiJ9.UGF5bG9hZA.AdwMgeerwtHoh-l192l60hp9wAHZFVJbLfD_UxMi70cwnZOYaRI1bKPWROc-mZZqwqT2SI-KGDKB34XO0aw_7XdtAG8GaSwFKdCAPZgoXD2YBJZCPEX3xKpRwcdOO8KpEHwJjyqOgzDO7iKvU8vcnwNrmxYbSW9ERBXukOXolLzeO_Jn"

///|
/// RFC 8037 A.1 Ed25519 private key.
let rfc_asym_ed_priv : String = "{\"kty\":\"OKP\",\"crv\":\"Ed25519\",\"d\":\"nWGxne_9WmC6hEr0kuwsxERJxWl7MmkZcDusAxyuf2A\",\"x\":\"11qYAYKxCrfVS_7TyWQHOg7hcvPapiMlrwIaaPcHURo\"}"

///|
/// RFC 8037 A.4 EdDSA token.
let rfc_asym_ed_token : String = "eyJhbGciOiJFZERTQSJ9.RXhhbXBsZSBvZiBFZDI1NTE5IHNpZ25pbmc.hgyY0il_MGCjP0JzlnLWG1PPOt7-09PGcvMg3AIbQR6dWbhijcNR4ki4iylGjg5BhVsPt9g7sVvpAr_MuM0KAg"

///|
/// RFC 8037 A.3 thumbprint.
let rfc_asym_ed_thumbprint : String = "kPrK_qmxVWaYVA9wwBF6Iuo3vVzz7TxHCTwXBygrS4k"

///|
/// RFC 7518 Appendix C: Bob's key.
let rfc_asym_c_bob : String = "{\"kty\":\"EC\",\"crv\":\"P-256\",\"x\":\"weNJy2HscCSM6AEDTDg04biOvhFhyyWvOHQfeF_PxMQ\",\"y\":\"e8lnCO-AlStT-NJVX-crhB7QRYhiix03illJOVAOyck\",\"d\":\"VEmDZpDXXK8p8N0Cndsxs924q6nS1RXFASRl6BfUqdw\"}"

///|
/// A token with the RFC 7518 Appendix C header (apu Alice, apv Bob, Alice's epk) and derived key, built with Node and decrypted by jose npm.
let rfc_asym_c_token : String = "eyJhbGciOiJFQ0RILUVTIiwiZW5jIjoiQTEyOEdDTSIsImFwdSI6IlFXeHBZMlUiLCJhcHYiOiJRbTlpIiwiZXBrIjp7Imt0eSI6IkVDIiwiY3J2IjoiUC0yNTYiLCJ4IjoiZ0kwR0FJTEJkdTdUNTNha3JGbU15R2NzRjNuNWRPN01td05CSEtXNVNWMCIsInkiOiJTTFdfeFNmZnpsUFdySEVWSTMwREhNXzRlZ1Z3dDNOUXFlVUQ3bk1GcHBzIn19..BwcHBwcHBwcHBwcH.pvE-YTB7Dv-b870fODFcVtJIww.ETihNP9WKqmI8AOK-k6Z1Q"

///|
/// RFC 7520 Figure 72 plaintext, as decrypted by jose npm.
let rfc_asym_p_oaep : String = "You can trust us to stick with you through thick and thin–to the bitter end. And you can trust us to keep any secret of yours–closer than you keep it yourself. But you cannot trust us to let you face trouble alone, and go off without a word. We are your friends, Frodo."

///|
/// jose npm keys: (name, public JWK, private JWK, SPKI PEM, PKCS#8 PEM).
let npm_keys : Array[(String, String, String, String, String)] = [
  (
    "rsa", "{\"kty\":\"RSA\",\"n\":\"xy7htv64QGC2NIM67OPpES02tX9E8UaZZ0Fvh2Ts-b68gxS_6zzrppaF4WzX1PJndnKwYxqBSKx14fdBQf1l-sfytOIcIr7Jep6KmXY0LREMOx-Qd8uB3RNx5t9YaeFbWfpwQ24HjYGB3zMlrLjtKWNeJakPNxZbBHc_qiWCqFZTR6HcN-vIiaQzyyBGhArLXMb60aR1G1IH3rq9d8C8JZLYoB-PoNxAx0THZl0udPcMB9fUh5xFC-3nMzE7tIdyKzcluUMBrQWhCJn63bd_eMv1LWrxsRSpmE6FrKp6gV5PzEN8GDoUcIJLPmjpECCik2MSFWREYqc1RAnaPgUPhQ\",\"e\":\"AQAB\"}",
    "{\"kty\":\"RSA\",\"n\":\"xy7htv64QGC2NIM67OPpES02tX9E8UaZZ0Fvh2Ts-b68gxS_6zzrppaF4WzX1PJndnKwYxqBSKx14fdBQf1l-sfytOIcIr7Jep6KmXY0LREMOx-Qd8uB3RNx5t9YaeFbWfpwQ24HjYGB3zMlrLjtKWNeJakPNxZbBHc_qiWCqFZTR6HcN-vIiaQzyyBGhArLXMb60aR1G1IH3rq9d8C8JZLYoB-PoNxAx0THZl0udPcMB9fUh5xFC-3nMzE7tIdyKzcluUMBrQWhCJn63bd_eMv1LWrxsRSpmE6FrKp6gV5PzEN8GDoUcIJLPmjpECCik2MSFWREYqc1RAnaPgUPhQ\",\"e\":\"AQAB\",\"d\":\"AaZ6ykhcAHSMrey0bUgKI1FLlb9jM9iQ5tEc-nM0n3EcIL3oRSuxDCVNIKwFMcd8YffbTEbo8VA0fdXNnZ1a3fQQJ72D3CnWg4SSw2i-T-1HO6osSUHPZqSFmhMZqW7rkdhIW9aqi1qaV94VntO9a01ed1NqQ9uUj3npdiBvb7ObqMeKyQo39wo1YwCvskemV7BoVFyBAyD2-Ex9_hwl_lHePE56zMDBGmJPxucObK0nE2P2OM2suniFScFm20hASYGPMlcRd9hvnwX7Yjn7Cmu860Q8A6CIhXNA1J3EvBCqJ-C48BWSYBZ4x-B-xv1fIitbXZsOSey1RbyTTQ1OoQ\",\"p\":\"571CpHW-PX-0-JI7VO9QwYlIDcexW-hRH6Xo8i0GQrBM27gKDRTXeUYzA6S-5SSlN_3xZDE2zmrguKMcx8TstYrBv-Sb66Rofa2Sh6x_v_UCQFR-TbBBN1VDyq4XzJldBhP1_qdsmAzHxjLgg8i7CQSzgnSmwM8s0tfNwYYbJak\",\"q\":\"3AkZLRyyBQYUvyFJgWQA70PR5KlhPiVXm7jWXwt8qkTHYE0cD2b747nrgDy_Ik8ayPBsg8cfb_XLw2mRGZDKjonmr-WAC7PMEEfi9L57gvqy6pdR3wAYriT5oC7ZtB0XV5uZ893woNoixfEATuRSNkv6vdkdvZMCEhDYIWFZzH0\",\"dp\":\"rY-2Je55eR34sGL1RPuoBAuJh6iUUT2B5K4h9Z97HN9l8Pm5rWp6pz3IX2Y4Au6bP4BWFrA1WAv8Gs0vdP8sOhueWNYjYS1VhStGn462b1JVSVD-97iWX5bgmyAgewAyB6dTilJips6LoQnh1VG1o19-AqrTaXzBGXi_hb2m_2E\",\"dq\":\"10LjaXngQv_u_glfswEV1P3hcrWuV7EKo2LR_kvrm1wMPY9Se1MB7Ijv9xX222bOSnTDhKwielLaFIPLm1pGf-ozUDPS8B_m7KqXQ16y0LHYpZ6CTwr2GjA8MlSDUS0AsAmfNLAVABhH2qRq68N9FneAh4jICrWuWeQ2vXlS87U\",\"qi\":\"gEAMLi_71hFDLNlzfvygpHMMZcyP2ysa864xSHKC4sep7WcaGX7RGPDAz3ghjilUUTaN1K2ynqWl9CrcLrxuhb4f8ht1RZRbalYHydepeDzVE6SeD6rmVEyOrC6SsvDGyIGItu_hgIWPzihEIoyDxdRiqez_ASOacEH5oWWQm5I\"}",
    "-----BEGIN PUBLIC KEY-----\nMIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAxy7htv64QGC2NIM67OPp\nES02tX9E8UaZZ0Fvh2Ts+b68gxS/6zzrppaF4WzX1PJndnKwYxqBSKx14fdBQf1l\n+sfytOIcIr7Jep6KmXY0LREMOx+Qd8uB3RNx5t9YaeFbWfpwQ24HjYGB3zMlrLjt\nKWNeJakPNxZbBHc/qiWCqFZTR6HcN+vIiaQzyyBGhArLXMb60aR1G1IH3rq9d8C8\nJZLYoB+PoNxAx0THZl0udPcMB9fUh5xFC+3nMzE7tIdyKzcluUMBrQWhCJn63bd/\neMv1LWrxsRSpmE6FrKp6gV5PzEN8GDoUcIJLPmjpECCik2MSFWREYqc1RAnaPgUP\nhQIDAQAB\n-----END PUBLIC KEY-----",
    "-----BEGIN PRIVATE KEY-----\nMIIEvwIBADANBgkqhkiG9w0BAQEFAASCBKkwggSlAgEAAoIBAQDHLuG2/rhAYLY0\ngzrs4+kRLTa1f0TxRplnQW+HZOz5vryDFL/rPOumloXhbNfU8md2crBjGoFIrHXh\n90FB/WX6x/K04hwivsl6noqZdjQtEQw7H5B3y4HdE3Hm31hp4VtZ+nBDbgeNgYHf\nMyWsuO0pY14lqQ83FlsEdz+qJYKoVlNHodw368iJpDPLIEaECstcxvrRpHUbUgfe\nur13wLwlktigH4+g3EDHRMdmXS509wwH19SHnEUL7eczMTu0h3IrNyW5QwGtBaEI\nmfrdt394y/UtavGxFKmYToWsqnqBXk/MQ3wYOhRwgks+aOkQIKKTYxIVZERipzVE\nCdo+BQ+FAgMBAAECggEAAaZ6ykhcAHSMrey0bUgKI1FLlb9jM9iQ5tEc+nM0n3Ec\nIL3oRSuxDCVNIKwFMcd8YffbTEbo8VA0fdXNnZ1a3fQQJ72D3CnWg4SSw2i+T+1H\nO6osSUHPZqSFmhMZqW7rkdhIW9aqi1qaV94VntO9a01ed1NqQ9uUj3npdiBvb7Ob\nqMeKyQo39wo1YwCvskemV7BoVFyBAyD2+Ex9/hwl/lHePE56zMDBGmJPxucObK0n\nE2P2OM2suniFScFm20hASYGPMlcRd9hvnwX7Yjn7Cmu860Q8A6CIhXNA1J3EvBCq\nJ+C48BWSYBZ4x+B+xv1fIitbXZsOSey1RbyTTQ1OoQKBgQDnvUKkdb49f7T4kjtU\n71DBiUgNx7Fb6FEfpejyLQZCsEzbuAoNFNd5RjMDpL7lJKU3/fFkMTbOauC4oxzH\nxOy1isG/5JvrpGh9rZKHrH+/9QJAVH5NsEE3VUPKrhfMmV0GE/X+p2yYDMfGMuCD\nyLsJBLOCdKbAzyzS183BhhslqQKBgQDcCRktHLIFBhS/IUmBZADvQ9HkqWE+JVeb\nuNZfC3yqRMdgTRwPZvvjueuAPL8iTxrI8GyDxx9v9cvDaZEZkMqOieav5YALs8wQ\nR+L0vnuC+rLql1HfABiuJPmgLtm0HRdXm5nz3fCg2iLF8QBO5FI2S/q92R29kwIS\nENghYVnMfQKBgQCtj7Yl7nl5HfiwYvVE+6gEC4mHqJRRPYHkriH1n3sc32Xw+bmt\nanqnPchfZjgC7ps/gFYWsDVYC/wazS90/yw6G55Y1iNhLVWFK0afjrZvUlVJUP73\nuJZfluCbICB7ADIHp1OKUmKmzouhCeHVUbWjX34CqtNpfMEZeL+Fvab/YQKBgQDX\nQuNpeeBC/+7+CV+zARXU/eFyta5XsQqjYtH+S+ubXAw9j1J7UwHsiO/3FfbbZs5K\ndMOErCJ6UtoUg8ubWkZ/6jNQM9LwH+bsqpdDXrLQsdilnoJPCvYaMDwyVINRLQCw\nCZ80sBUAGEfapGrrw30Wd4CHiMgKta5Z5Da9eVLztQKBgQCAQAwuL/vWEUMs2XN+\n/KCkcwxlzI/bKxrzrjFIcoLix6ntZxoZftEY8MDPeCGOKVRRNo3UrbKepaX0Ktwu\nvG6Fvh/yG3VFlFtqVgfJ16l4PNUTpJ4PquZUTI6sLpKy8MbIgYi27+GAhY/OKEQi\njIPF1GKp7P8BI5pwQfmhZZCbkg==\n-----END PRIVATE KEY-----",
  ),
  (
    "p256", "{\"kty\":\"EC\",\"x\":\"5sspLuQ150W_0sxzk-PhrDmsjbp6nnBob43IPo6_mPU\",\"y\":\"HqKqDgW4bA6n0QaqGhpV4HVJxHitRkwbAc6BQxNBBfE\",\"crv\":\"P-256\"}",
    "{\"kty\":\"EC\",\"x\":\"5sspLuQ150W_0sxzk-PhrDmsjbp6nnBob43IPo6_mPU\",\"y\":\"HqKqDgW4bA6n0QaqGhpV4HVJxHitRkwbAc6BQxNBBfE\",\"crv\":\"P-256\",\"d\":\"eYwQUQ9wJMH662Ug8qrMuSebnSDT1jd289AO7QoPkms\"}",
    "-----BEGIN PUBLIC KEY-----\nMFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE5sspLuQ150W/0sxzk+PhrDmsjbp6\nnnBob43IPo6/mPUeoqoOBbhsDqfRBqoaGlXgdUnEeK1GTBsBzoFDE0EF8Q==\n-----END PUBLIC KEY-----",
    "-----BEGIN PRIVATE KEY-----\nMIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgeYwQUQ9wJMH662Ug\n8qrMuSebnSDT1jd289AO7QoPkmuhRANCAATmyyku5DXnRb/SzHOT4+GsOayNunqe\ncGhvjcg+jr+Y9R6iqg4FuGwOp9EGqhoaVeB1ScR4rUZMGwHOgUMTQQXx\n-----END PRIVATE KEY-----",
  ),
  (
    "p384", "{\"kty\":\"EC\",\"x\":\"TgDsutVGT69AJbEiGmX2NOLiSH121beSH5tXFyXUEdBUMdLLr5qj3IN3A-wv_PKN\",\"y\":\"Rvmx8BaHNQzciBrq0eYRy38mFMX5XmX2cGH4nXsvbRhKgLygtwt-t6IA2IVFuf5F\",\"crv\":\"P-384\"}",
    "{\"kty\":\"EC\",\"x\":\"TgDsutVGT69AJbEiGmX2NOLiSH121beSH5tXFyXUEdBUMdLLr5qj3IN3A-wv_PKN\",\"y\":\"Rvmx8BaHNQzciBrq0eYRy38mFMX5XmX2cGH4nXsvbRhKgLygtwt-t6IA2IVFuf5F\",\"crv\":\"P-384\",\"d\":\"rnb40lMBbJRjL-Qr0YuKb2lyOl1-AqHlr0zzBH5YxMsb5TbcGku4kvOgJQ8JcAo2\"}",
    "-----BEGIN PUBLIC KEY-----\nMHYwEAYHKoZIzj0CAQYFK4EEACIDYgAETgDsutVGT69AJbEiGmX2NOLiSH121beS\nH5tXFyXUEdBUMdLLr5qj3IN3A+wv/PKNRvmx8BaHNQzciBrq0eYRy38mFMX5XmX2\ncGH4nXsvbRhKgLygtwt+t6IA2IVFuf5F\n-----END PUBLIC KEY-----",
    "-----BEGIN PRIVATE KEY-----\nMIG2AgEAMBAGByqGSM49AgEGBSuBBAAiBIGeMIGbAgEBBDCudvjSUwFslGMv5CvR\ni4pvaXI6XX4CoeWvTPMEfljEyxvlNtwaS7iS86AlDwlwCjahZANiAAROAOy61UZP\nr0AlsSIaZfY04uJIfXbVt5Ifm1cXJdQR0FQx0suvmqPcg3cD7C/88o1G+bHwFoc1\nDNyIGurR5hHLfyYUxfleZfZwYfidey9tGEqAvKC3C363ogDYhUW5/kU=\n-----END PRIVATE KEY-----",
  ),
  (
    "p521", "{\"kty\":\"EC\",\"x\":\"AKSiTYQpqQQXu04tJbWxIcmD_uIjqCHzjCm-CDJ_3USipcO3DO3ALj6ZTj_YuVK8npcVWhD9SlG1C0RgwNSIkhW_\",\"y\":\"AQEYUS1O6g1QL7l4hBKnysIQ0JkkoAs5HoMKjua6IlGf9t1t7vPoi0BZDpGm118CQdvHzO9pC5A3ctyShzQPkoiz\",\"crv\":\"P-521\"}",
    "{\"kty\":\"EC\",\"x\":\"AKSiTYQpqQQXu04tJbWxIcmD_uIjqCHzjCm-CDJ_3USipcO3DO3ALj6ZTj_YuVK8npcVWhD9SlG1C0RgwNSIkhW_\",\"y\":\"AQEYUS1O6g1QL7l4hBKnysIQ0JkkoAs5HoMKjua6IlGf9t1t7vPoi0BZDpGm118CQdvHzO9pC5A3ctyShzQPkoiz\",\"crv\":\"P-521\",\"d\":\"AeIDL4LeAKkznP9UmffEp8xd9lxAQJJRbKrls67LA5cY7D4IY_uVXHciDOcwewAXNkNjDC4DfVqJk7TyGbdd7-9N\"}",
    "-----BEGIN PUBLIC KEY-----\nMIGbMBAGByqGSM49AgEGBSuBBAAjA4GGAAQApKJNhCmpBBe7Ti0ltbEhyYP+4iOo\nIfOMKb4IMn/dRKKlw7cM7cAuPplOP9i5UryelxVaEP1KUbULRGDA1IiSFb8BARhR\nLU7qDVAvuXiEEqfKwhDQmSSgCzkegwqO5roiUZ/23W3u8+iLQFkOkabXXwJB28fM\n72kLkDdy3JKHNA+SiLM=\n-----END PUBLIC KEY-----",
    "-----BEGIN PRIVATE KEY-----\nMIHuAgEAMBAGByqGSM49AgEGBSuBBAAjBIHWMIHTAgEBBEIB4gMvgt4AqTOc/1SZ\n98SnzF32XEBAklFsquWzrssDlxjsPghj+5VcdyIM5zB7ABc2Q2MMLgN9WomTtPIZ\nt13v702hgYkDgYYABACkok2EKakEF7tOLSW1sSHJg/7iI6gh84wpvggyf91EoqXD\ntwztwC4+mU4/2LlSvJ6XFVoQ/UpRtQtEYMDUiJIVvwEBGFEtTuoNUC+5eIQSp8rC\nENCZJKALOR6DCo7muiJRn/bdbe7z6ItAWQ6RptdfAkHbx8zvaQuQN3Lckoc0D5KI\nsw==\n-----END PRIVATE KEY-----",
  ),
  (
    "ed", "{\"kty\":\"OKP\",\"crv\":\"Ed25519\",\"x\":\"0qBcsqDHDxghCJVFVLAu_ml6hoK35lrRgNXt1oRxIbk\"}",
    "{\"kty\":\"OKP\",\"crv\":\"Ed25519\",\"x\":\"0qBcsqDHDxghCJVFVLAu_ml6hoK35lrRgNXt1oRxIbk\",\"d\":\"3p9P1xXbChfge1jvV9r0MniSTUYFbRB5jtZ-sexyIzM\"}",
    "-----BEGIN PUBLIC KEY-----\nMCowBQYDK2VwAyEA0qBcsqDHDxghCJVFVLAu/ml6hoK35lrRgNXt1oRxIbk=\n-----END PUBLIC KEY-----",
    "-----BEGIN PRIVATE KEY-----\nMC4CAQAwBQYDK2VwBCIEIN6fT9cV2woX4HtY71fa9DJ4kk1GBW0QeY7WfrHsciMz\n-----END PRIVATE KEY-----",
  ),
  (
    "rsaEnc", "{\"kty\":\"RSA\",\"n\":\"-KuDZHqBeb1PIlaMw1UkaOh31SoP_c752x_XK-Kl_Oh4plSlN_37yjtksNyoDJVQpJeQL9CixNAiTdxsb0ck9WGxkcbmBI7Fx20bUTXH5cLvXZMj3ZnqqPNHS9sMQSpq6TbETdxa2rMXvUwVPM04yPp3NwOEEJWZDij4wDqpc9mWCiOniQpkGXiqM9cTP_nv2SZP8o4-5I4UN6m4lYCrkTxrlp6n2cvL8TOx2Ie9EdM4CHKzXFQKSLsnzete1_Px3nafK-NP2HKYS6cqw5TS6CNtCzEoYjd07Be8sotJkR0AbPqOcAj6iBm692suptrF9t1G8Iwe5JDTLVxBnHbPyQ\",\"e\":\"AQAB\"}",
    "{\"kty\":\"RSA\",\"n\":\"-KuDZHqBeb1PIlaMw1UkaOh31SoP_c752x_XK-Kl_Oh4plSlN_37yjtksNyoDJVQpJeQL9CixNAiTdxsb0ck9WGxkcbmBI7Fx20bUTXH5cLvXZMj3ZnqqPNHS9sMQSpq6TbETdxa2rMXvUwVPM04yPp3NwOEEJWZDij4wDqpc9mWCiOniQpkGXiqM9cTP_nv2SZP8o4-5I4UN6m4lYCrkTxrlp6n2cvL8TOx2Ie9EdM4CHKzXFQKSLsnzete1_Px3nafK-NP2HKYS6cqw5TS6CNtCzEoYjd07Be8sotJkR0AbPqOcAj6iBm692suptrF9t1G8Iwe5JDTLVxBnHbPyQ\",\"e\":\"AQAB\",\"d\":\"H0J8UXC-_v1HyeLEbjexTIjQq5jOitLugNfHVkp3IExfAlXIsTm54cnGlh8e9vn8Obyd0QzysTgS3-PSM8jnQfuGdXNh7fe-sBusn_BZUS5IpeQ90XksURHICCagqz54Uxnh4oHNYAm8dbzvPIX12fn2a5GDFAyiQW_wGUYmkBvuO59W7mMG91tsileKg3-MZN7C9hQ5l5nKq2IQTBk-hLxXjJZi26hvdfH59jJp9yakRs5XfNbYzTJ8hYiit7zwR_hf7LBsJ40B3AAuYf7peT_Txwd140cSqqW19wLcjtYBwi2HV4cJrLjS0sZdvWEFQZMYwdphwqqrqDvq54WqSQ\",\"p\":\"_REXKOI-q1CROiDZkGwzERmbTSnXAcLpfBR4fZtnTP1lI7Zb_yge1iLDrT152YOLV40Ln47YcUMdse0IAOdY15wp1mTaOwMjTn2Hyl2vPWz1iMKojHAjfHTvBKI7h3yP1dLMLp6UN_1I3FSNP4Z0pfvkP6_ekzz8t-4_00uKVZU\",\"q\":\"-41gYFUK2jk9FHICyFJ6Qu6dXXY5nk3VTy_NCx5YXhizVdSMMkVn8SYpDHo6lU92TZlCvkBaALaV_vmCVO60nQj-zu2WSOXd7z2o-WIsonr_vx-uEixfkwzETRX85e7fZlnhg1lgNsfUOWYwluaj-QbQ_sVnkHA9Ex-tgmQ73GU\",\"dp\":\"eCf-NBZAJT1KxyvDwVPuZ0ceOuQLxzVRgO2DTDhWMvL5a5xxT9Qv2AKHoCDZUxKnPXmltCuxzw1L8ygVLcCqqSznnHkkOPLDd8gYilgzFVo_tqCeQJgZ8UTgG_Yfh7P341GESvpWa8MiLiMjMa9YgVr5Q9fwOT6yy24e9ecfFoU\",\"dq\":\"M_Wa36sRR8wk6rE2E-y9Zk_lX2XJNwK6udWU0-Qbuqv9dxAlOUkO1EfemL4ylZ7JP_QVTjj6nkUYrIcbPbHkyr8N6u42aa5Zbk5dNc3qjFE9vFut2AEkaLptXcLZ7yCtMnYEV95BOm-CTaznAnR3kDuxNb7Oyo30f5u-ej18A-U\",\"qi\":\"g32MHEoFxypSWmTVHLCwYCHMcpZlj2ba4CiYolFuHDIG6MNiFbU300vBD008kwEoAtNTmtopE-MW9g1Mp662b1B44nvlzQa-1LDqbaR0y5zZEEFiLgXW7t_2Gr5tkgJ2Qcr_QJVL-CFMfUeyZwmOzs7X8lq_4Q8IU81iwHSfZ7c\"}",
    "-----BEGIN PUBLIC KEY-----\nMIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA+KuDZHqBeb1PIlaMw1Uk\naOh31SoP/c752x/XK+Kl/Oh4plSlN/37yjtksNyoDJVQpJeQL9CixNAiTdxsb0ck\n9WGxkcbmBI7Fx20bUTXH5cLvXZMj3ZnqqPNHS9sMQSpq6TbETdxa2rMXvUwVPM04\nyPp3NwOEEJWZDij4wDqpc9mWCiOniQpkGXiqM9cTP/nv2SZP8o4+5I4UN6m4lYCr\nkTxrlp6n2cvL8TOx2Ie9EdM4CHKzXFQKSLsnzete1/Px3nafK+NP2HKYS6cqw5TS\n6CNtCzEoYjd07Be8sotJkR0AbPqOcAj6iBm692suptrF9t1G8Iwe5JDTLVxBnHbP\nyQIDAQAB\n-----END PUBLIC KEY-----",
    "-----BEGIN PRIVATE KEY-----\nMIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQD4q4NkeoF5vU8i\nVozDVSRo6HfVKg/9zvnbH9cr4qX86HimVKU3/fvKO2Sw3KgMlVCkl5Av0KLE0CJN\n3GxvRyT1YbGRxuYEjsXHbRtRNcflwu9dkyPdmeqo80dL2wxBKmrpNsRN3Frasxe9\nTBU8zTjI+nc3A4QQlZkOKPjAOqlz2ZYKI6eJCmQZeKoz1xM/+e/ZJk/yjj7kjhQ3\nqbiVgKuRPGuWnqfZy8vxM7HYh70R0zgIcrNcVApIuyfN617X8/Hedp8r40/YcphL\npyrDlNLoI20LMShiN3TsF7yyi0mRHQBs+o5wCPqIGbr3ay6m2sX23UbwjB7kkNMt\nXEGcds/JAgMBAAECggEAH0J8UXC+/v1HyeLEbjexTIjQq5jOitLugNfHVkp3IExf\nAlXIsTm54cnGlh8e9vn8Obyd0QzysTgS3+PSM8jnQfuGdXNh7fe+sBusn/BZUS5I\npeQ90XksURHICCagqz54Uxnh4oHNYAm8dbzvPIX12fn2a5GDFAyiQW/wGUYmkBvu\nO59W7mMG91tsileKg3+MZN7C9hQ5l5nKq2IQTBk+hLxXjJZi26hvdfH59jJp9yak\nRs5XfNbYzTJ8hYiit7zwR/hf7LBsJ40B3AAuYf7peT/Txwd140cSqqW19wLcjtYB\nwi2HV4cJrLjS0sZdvWEFQZMYwdphwqqrqDvq54WqSQKBgQD9ERco4j6rUJE6INmQ\nbDMRGZtNKdcBwul8FHh9m2dM/WUjtlv/KB7WIsOtPXnZg4tXjQufjthxQx2x7QgA\n51jXnCnWZNo7AyNOfYfKXa89bPWIwqiMcCN8dO8EojuHfI/V0swunpQ3/UjcVI0/\nhnSl++Q/r96TPPy37j/TS4pVlQKBgQD7jWBgVQraOT0UcgLIUnpC7p1ddjmeTdVP\nL80LHlheGLNV1IwyRWfxJikMejqVT3ZNmUK+QFoAtpX++YJU7rSdCP7O7ZZI5d3v\nPaj5Yiyiev+/H64SLF+TDMRNFfzl7t9mWeGDWWA2x9Q5ZjCW5qP5BtD+xWeQcD0T\nH62CZDvcZQKBgHgn/jQWQCU9Sscrw8FT7mdHHjrkC8c1UYDtg0w4VjLy+WuccU/U\nL9gCh6Ag2VMSpz15pbQrsc8NS/MoFS3Aqqks55x5JDjyw3fIGIpYMxVaP7agnkCY\nGfFE4Bv2H4ez9+NRhEr6VmvDIi4jIzGvWIFa+UPX8Dk+sstuHvXnHxaFAoGAM/Wa\n36sRR8wk6rE2E+y9Zk/lX2XJNwK6udWU0+Qbuqv9dxAlOUkO1EfemL4ylZ7JP/QV\nTjj6nkUYrIcbPbHkyr8N6u42aa5Zbk5dNc3qjFE9vFut2AEkaLptXcLZ7yCtMnYE\nV95BOm+CTaznAnR3kDuxNb7Oyo30f5u+ej18A+UCgYEAg32MHEoFxypSWmTVHLCw\nYCHMcpZlj2ba4CiYolFuHDIG6MNiFbU300vBD008kwEoAtNTmtopE+MW9g1Mp662\nb1B44nvlzQa+1LDqbaR0y5zZEEFiLgXW7t/2Gr5tkgJ2Qcr/QJVL+CFMfUeyZwmO\nzs7X8lq/4Q8IU81iwHSfZ7c=\n-----END PRIVATE KEY-----",
  ),
  (
    "ecdh256", "{\"kty\":\"EC\",\"x\":\"jV-HLi29L1eC8vOo8FUECosuMO3vRsLzEmiibi1dHXQ\",\"y\":\"LTzQjg7LfrwAw1vvhVoMuD6xpLcMn1viP5vlZvZi93U\",\"crv\":\"P-256\"}",
    "{\"kty\":\"EC\",\"x\":\"jV-HLi29L1eC8vOo8FUECosuMO3vRsLzEmiibi1dHXQ\",\"y\":\"LTzQjg7LfrwAw1vvhVoMuD6xpLcMn1viP5vlZvZi93U\",\"crv\":\"P-256\",\"d\":\"aTBW1KGo31X88G0mI1J2RVDIgnw_hXX9WRUcGbs6-yY\"}",
    "-----BEGIN PUBLIC KEY-----\nMFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEjV+HLi29L1eC8vOo8FUECosuMO3v\nRsLzEmiibi1dHXQtPNCODst+vADDW++FWgy4PrGktwyfW+I/m+Vm9mL3dQ==\n-----END PUBLIC KEY-----",
    "-----BEGIN PRIVATE KEY-----\nMIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgaTBW1KGo31X88G0m\nI1J2RVDIgnw/hXX9WRUcGbs6+yahRANCAASNX4cuLb0vV4Ly86jwVQQKiy4w7e9G\nwvMSaKJuLV0ddC080I4Oy368AMNb74VaDLg+saS3DJ9b4j+b5Wb2Yvd1\n-----END PRIVATE KEY-----",
  ),
  (
    "ecdh384", "{\"kty\":\"EC\",\"x\":\"kASud51_mvWkYAZkWGJ6llIT3_-cVslJjJAmLECf-QIp3u4B0EPo2CLfOpSPsCXg\",\"y\":\"g2PaMKc0OSKkkHxwEsGwZFZdR_u6hqASh8SfIRdkzbHosPopZnOaVf8uhCD30aUr\",\"crv\":\"P-384\"}",
    "{\"kty\":\"EC\",\"x\":\"kASud51_mvWkYAZkWGJ6llIT3_-cVslJjJAmLECf-QIp3u4B0EPo2CLfOpSPsCXg\",\"y\":\"g2PaMKc0OSKkkHxwEsGwZFZdR_u6hqASh8SfIRdkzbHosPopZnOaVf8uhCD30aUr\",\"crv\":\"P-384\",\"d\":\"ViE0bb92rrVPoFpqTc7KeoA344ENik_UNV0REJZ06l6hnQ7xnfRlq-S-zWWKsvwq\"}",
    "-----BEGIN PUBLIC KEY-----\nMHYwEAYHKoZIzj0CAQYFK4EEACIDYgAEkASud51/mvWkYAZkWGJ6llIT3/+cVslJ\njJAmLECf+QIp3u4B0EPo2CLfOpSPsCXgg2PaMKc0OSKkkHxwEsGwZFZdR/u6hqAS\nh8SfIRdkzbHosPopZnOaVf8uhCD30aUr\n-----END PUBLIC KEY-----",
    "-----BEGIN PRIVATE KEY-----\nMIG2AgEAMBAGByqGSM49AgEGBSuBBAAiBIGeMIGbAgEBBDBWITRtv3autU+gWmpN\nzsp6gDfjgQ2KT9Q1XREQlnTqXqGdDvGd9GWr5L7NZYqy/CqhZANiAASQBK53nX+a\n9aRgBmRYYnqWUhPf/5xWyUmMkCYsQJ/5Aine7gHQQ+jYIt86lI+wJeCDY9owpzQ5\nIqSQfHASwbBkVl1H+7qGoBKHxJ8hF2TNseiw+ilmc5pV/y6EIPfRpSs=\n-----END PRIVATE KEY-----",
  ),
  (
    "ecdh521", "{\"kty\":\"EC\",\"x\":\"AUpev78qeWrY7_xg7aUHRkxbkmE5_esv4ZZRS_ap_RZ0r6bWipWFrzwLgWbMQdPejxrHaeJHo7y88o7E5Gc7VBOZ\",\"y\":\"AaxVWhdxB_E4waYSehQD5FoAyQ1Adl5eR9wMi0pu52SpKIsARmplQ__o6HsWMLREXL4Xv0-pmXUk6W7iVC2i5rv1\",\"crv\":\"P-521\"}",
    "{\"kty\":\"EC\",\"x\":\"AUpev78qeWrY7_xg7aUHRkxbkmE5_esv4ZZRS_ap_RZ0r6bWipWFrzwLgWbMQdPejxrHaeJHo7y88o7E5Gc7VBOZ\",\"y\":\"AaxVWhdxB_E4waYSehQD5FoAyQ1Adl5eR9wMi0pu52SpKIsARmplQ__o6HsWMLREXL4Xv0-pmXUk6W7iVC2i5rv1\",\"crv\":\"P-521\",\"d\":\"AdmpcEmalNljudl2SmmjiZ67rxAtPU3sQKeX0sawkruUp624xFoPWO49tNX0B_k-b0zvHBXPsZCRFOJiPzyypuz2\"}",
    "-----BEGIN PUBLIC KEY-----\nMIGbMBAGByqGSM49AgEGBSuBBAAjA4GGAAQBSl6/vyp5atjv/GDtpQdGTFuSYTn9\n6y/hllFL9qn9FnSvptaKlYWvPAuBZsxB096PGsdp4kejvLzyjsTkZztUE5kBrFVa\nF3EH8TjBphJ6FAPkWgDJDUB2Xl5H3AyLSm7nZKkoiwBGamVD/+joexYwtERcvhe/\nT6mZdSTpbuJULaLmu/U=\n-----END PUBLIC KEY-----",
    "-----BEGIN PRIVATE KEY-----\nMIHuAgEAMBAGByqGSM49AgEGBSuBBAAjBIHWMIHTAgEBBEIB2alwSZqU2WO52XZK\naaOJnruvEC09TexAp5fSxrCSu5SnrbjEWg9Y7j201fQH+T5vTO8cFc+xkJEU4mI/\nPLKm7PahgYkDgYYABAFKXr+/Knlq2O/8YO2lB0ZMW5JhOf3rL+GWUUv2qf0WdK+m\n1oqVha88C4FmzEHT3o8ax2niR6O8vPKOxORnO1QTmQGsVVoXcQfxOMGmEnoUA+Ra\nAMkNQHZeXkfcDItKbudkqSiLAEZqZUP/6Oh7FjC0RFy+F79PqZl1JOlu4lQtoua7\n9Q==\n-----END PRIVATE KEY-----",
  ),
  (
    "x25519", "{\"kty\":\"OKP\",\"crv\":\"X25519\",\"x\":\"njFzli9LDdWCIHNI8of1jhqWZympxfM60wtJI1mK3C4\"}",
    "{\"kty\":\"OKP\",\"crv\":\"X25519\",\"x\":\"njFzli9LDdWCIHNI8of1jhqWZympxfM60wtJI1mK3C4\",\"d\":\"UL90blJAyTTLbpuGamIUXXj2vjdvijasdmzkNlH7n18\"}",
    "-----BEGIN PUBLIC KEY-----\nMCowBQYDK2VuAyEAnjFzli9LDdWCIHNI8of1jhqWZympxfM60wtJI1mK3C4=\n-----END PUBLIC KEY-----",
    "-----BEGIN PRIVATE KEY-----\nMC4CAQAwBQYDK2VuBCIEIFC/dG5SQMk0y26bhmpiFF149r43b4o2rHZs5DZR+59f\n-----END PRIVATE KEY-----",
  ),
]

///|
/// jose npm CompactSign and SignJWT tokens: (alg, key name, JWS, JWT).
let npm_jws : Array[(String, String, String, String)] = [
  (
    "RS256", "rsa", "eyJhbGciOiJSUzI1NiIsImtpZCI6Im5wbS1yc2EifQ.eyJzdWIiOiJhbGljZSIsIm4iOjF9.NnRvltHyOiuqUdpkO8LtEdUv6xHZ0qt2LFWN5XGiocNGzCPGeUWw8yYtRH209HYbU0IP3Lmn0oWrSHIIcDuCinfm269mq28wRWn7VuOXTbIa3-TJxa46Df5PRsxzjwCV-wCOYcchSSvbO2tMh995rLTxqzo2nmQgoVq8sA2ZkLieJSxeVUvaowKKXrgoViy4DX3ZgDkBbCBZItxOoyTllPfsvN9TWxnEDmq8PKwEM5uEuevlWxKM2ChMUOXWtwHbbPHaztcZPvyFbLrih5M2ck7m0o1Ks144qAavdhV3vw3MZarryftzFlfhHecNjAxV0Tnh_onZtwLAO6xmB6yKbA",
    "eyJhbGciOiJSUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiJhbGljZSIsIm4iOjF9.IzqXg7mkgAyVUAGCDqkAauctDpBFlOUAxTn29aVS-M_Hjk6gm1_JS-mfx0z5F4K8uQSPKeeTyFqwMSqnWrbbNMEWvM0-VOQS5rg-lGaMJICVQgM2U1ARYVwb_OM2ETJKZJcPU0xcWpAy7SZpGPObW8gdTo676Af_v-ZqvsCJNKp2TZovj4_Ae_8tLy_A0GoLIPJMvXef5Wj0iSOCwbAJUzz_1HyGf0pZ5YcFtr9OlnF9eV3esJl02Ra_EUxqQT7Mg_F7ZLXSYFcS633EAyHxacA1YdZwF1ZkzGQ8tGyIHv1Bqk-RdwLQEgRsHn6Qcf-TIxUV72OxyoP7kFqZsqno2w",
  ),
  (
    "RS384", "rsa", "eyJhbGciOiJSUzM4NCIsImtpZCI6Im5wbS1yc2EifQ.eyJzdWIiOiJhbGljZSIsIm4iOjF9.v5gE8wigZYAztNHNRI45pyGHtvSSEvj0v_2UCIaITazfwTGOotkIvJPc9Nez35Z355nyT8UD0efGNQwxaobyOjAkEQ4hyRwhhx4Pb7efF0KzcowsiHGFqLn76AoQ7fsiMZTEb7hF7p1lJj6G6s4snLKCDGMCOhylEEAWw6mmrGd3BeNB28VpsLOy8L6GFePqKVRBJFyCi7aXuzcQ7yrTk14PW26oK1i5S6d1yoFmCuL_4I6y6HnNrephpAeag5zfo9ds7vi0wrkJ7oybko3cGwW2AK8Y2xWx_nNmDo6Br2JVdQiHaQ33XhsdNbmS1_URhWudbiFN4K0bC49kX0NLjw",
    "eyJhbGciOiJSUzM4NCIsInR5cCI6IkpXVCJ9.eyJzdWIiOiJhbGljZSIsIm4iOjF9.rtCEBhSEY3q2AQYvJe0S5lByoIUpuYG9mVq0CK2s6RZXDugXA_O6hxcFo0JHKCAFNKzYv3JHeCP3Trob4B_9ha9zGI7Q32p5kz951PdBY-fYDz5siu_jbYer33CzUuCQzbENJahC4EzsyBIcC1GVsTpza8eGkQHoYpSqhk-sUwA92iM-P3qUnghU2f29xqs_InQ1QZU22yBC0xHujq3AwZ2U6azw03mq2zm0j_vqClbTqmIuKVQNd5tQI-f_9k3i50FnwmrDs6GE_3dp7Ry1bLL92Sh2xEx0oSUtDdFSCMjqwu5JUGQzm-wmDq4s9_z8W2bztpVqwzTTZkxhWJaeLA",
  ),
  (
    "RS512", "rsa", "eyJhbGciOiJSUzUxMiIsImtpZCI6Im5wbS1yc2EifQ.eyJzdWIiOiJhbGljZSIsIm4iOjF9.vwlgDkAxKZY_7CSYpXDl3pCWIFjr4fguZBQA4cF75RhvgnoNJEbQSpHBIHl0VUFPKvA9StGnl26HgxnGXDoRBcDlCanwUZEyx_eT0Gf3irfXb8GLD2zWFryJZ886jvPkkg3GAWRWJLyOudjmyUtdZXpeR-MfrClbGrdRuICrmTpavpt2NDPWDdqh_Jc5g0lJ17Z1FOp_OnZZ5LG6vEyXNi4JRZuFkqd0ZvizAd6LE_hwRjYbbw8FyOoC1wjdbd9GiXVacyVgk7u4DU5lLeIPJFLN6WnMLHsQFeGs-HSYtRzhsKPEEUUKeu0JusUhmHlVjx1pbcon0vxMCSGnKOZQzg",
    "eyJhbGciOiJSUzUxMiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiJhbGljZSIsIm4iOjF9.OtV_v3_L3xbmxzVwT5Bxk93IoATtZ8q6d3XxDpxj2NKYHJb4f3_LW-77rqNZkDafXFhs-imREL0ta5UuDTjFCMXYzF10QBpJrQqvqaZCF23G6ITiRVrAJi-_lK49y4RQBdU8Ye7uCBjKEZDWuw5CT2cx_XwLOVkmzBr14Im9dg5bNp6aSYeSAFyfIExm0vsHiI8dN0Z7kiuFm3qxfsTDwRnZVuNh-QdyjQ13gibFqAvDv3OzfW7J-jlpAU52xuVgGx0qdqCEPw1X5oI-x4HqKPjXrarrCkQKJK2KbtjH4eoGY7taliUdKu0pB_LxWFtjVwY7qwuM3XE7E3Bzgj_QQg",
  ),
  (
    "PS256", "rsa", "eyJhbGciOiJQUzI1NiIsImtpZCI6Im5wbS1yc2EifQ.eyJzdWIiOiJhbGljZSIsIm4iOjF9.R6_s26y-jHl5G7Qk6S7VRwWt1-X19CiAuhuAVXumdQ2WJpIteMAQykdh5Zo5-iufmfU1sKsX5XL3OeXhpn9pI3C735V7v5IKu0OK1eTUUePUwfoOtg9CUvK2iGBwpwgX5_uawLsbXTRuVQbO18okN_ZMQcR2SoiJ0NhepiSYlhk2FvPMNcXOVEhZaDpSVRAuHDBf78-RD2NtF_vNlRRgofqaa4EGE5KZ07pMMa2FJDR5amcTtySXQ-CE6HRiB_XBsb7ZJhH2rArUegBZGuepddkHqG-wnRwT6R0NFJrx91_qlNcY-snWGctruvyCTHj3BwTKRo2Ts0Oss4OREFLYTg",
    "eyJhbGciOiJQUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiJhbGljZSIsIm4iOjF9.r6wHNnEhbV0lzQB6YHeUAsv3lNLKHx6v4iDF5sxhlaEERGUAvOL7qvEi7vr2egta9CwU75tNfw0bHZTZ2sOqRZ66sZtYXwIArBQFC8NJOa41G0CwaZS5kcxqFOMJUjRrWH2BYy-4LKcgbobkbaDYSvt_p-KAL4DRfzRMzwXaDIFIF2B_JlQc_hQc_F_fVW1NSFpppkR41G9iAjPZLKknTUqikBWNL7PFqgUWFlKUOJ3jL-BEb4OmWu1whyP8udeVQk5FxmJmNy3_RojQUJkMjvYNVO3lsvjdxWXerKnbc44By77n-ciB-GxIgyrQzapj8smyGF3r5fu6E2lUH9xG_w",
  ),
  (
    "PS384", "rsa", "eyJhbGciOiJQUzM4NCIsImtpZCI6Im5wbS1yc2EifQ.eyJzdWIiOiJhbGljZSIsIm4iOjF9.oP975RqjCjGsI4DM2vgeTdp3lh815Sqk99GIflIkzS3FPXT5fdBD0TCfcsTmhhneQvubj3rJWNmFhjYBD3vtfrhoN9i4IxBcfYFgGgomkNuwSb0GhDltH74cNt9DRpVn26rd2zo_nW1yAbLP7x0GtxPrE0UX3f_3yCF8KIDNrmkhLioZ-kUUczybjURfqubEH3Cj32V_pdDM0MqQgBbqkRCjaSF4U-d_f2q42cb-66GddGEb1jspmtLNMZJxRpXCsodMtObzy8LDkiEPpHrobv25bbjDxqIEchgCqQwHf7wl_L2jW-TD8z93ZQ1FLj_mQmSo8lqrSi14C-2uG0Cg_Q",
    "eyJhbGciOiJQUzM4NCIsInR5cCI6IkpXVCJ9.eyJzdWIiOiJhbGljZSIsIm4iOjF9.f2_oTZG_qSt619_UGmM5FMfEzMUl08nAAbfvU2FgSCJ706RHvFa4z--a2AGyGM3ac55sdSI3jn7jWQK0Yg8oGFcQuGHgqevIMNwg6lYBfuyDP9VQaRYER-s6YFKSxI7yly0iphgS20XEkZsdlEBQ-I7AobA4BAaM-wDWmWCrd_jtAYk4S5GqQrmpl7VcYOkRdg62eOpkBR0ZY3zDTVtDs5ZI5bB6Ydzt-54KtAXXAoKojZMOa2k2cavP17Xd05ds_SwCEVG8k6bOpNuIKCRT0w8xyQ9iACn6Q_N93c_y1GUtQ8JMaQtT8jo7bwyG_rat_8x6K0VbckiLMp6LHmy8tw",
  ),
  (
    "PS512", "rsa", "eyJhbGciOiJQUzUxMiIsImtpZCI6Im5wbS1yc2EifQ.eyJzdWIiOiJhbGljZSIsIm4iOjF9.l7nsN8CJJ20M8W_3iRFQxA0ba-tGQ-aPlH9PUdox78dwlir9pr8c87oisnf6qM_5izBGiz6tsreBdXnSQusD35HQP8lrGoF9s01PLnTB_NZ8fJ-XUduzZCcMRpHE91kQhpBXIL8XKXm24K656Y7ROtgJc_eVOWg1hHl4xuKrXTyu2N0-UNcPWuK6S6WXaT6LZt14Fj2JZyNjSxwZY1TdIL4MpLel4w_t5dcnQrXUyJhmgu6djwGaUUTiAQoQ5STwH99qu6uyF2Vzalz-O-qnlIvXh-EK4bDJUdtniosnlMepQxSmZ0XhVb92PUybzNAS_NT60EEunyFbljgAOY7AYQ",
    "eyJhbGciOiJQUzUxMiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiJhbGljZSIsIm4iOjF9.lLPogePnquGD_qSTi6uoFBhjG3mZkFgi1uGGh69AF-lV1mcpV6VX8rK3b7kr5KE1WXz3MRO7zpLS1IV5o6cdwvfJMfiE4Gv2v8572K-xDT5simgMRGYOqb0GjFYcFzjgV5ir2_5I-BybV-TA7zLTPV6WIiKEyiBD9hcQM_kFpJzPvsaeuI-UjAlGntHd8azdQOlezUy80ruQFbNszV2_IGYddxCnaMbYOkKxCEJvE269oyMPSVM_Q1uord4PEFRqf1H_auEw9NTMmA1T28_aoxj4_MxdPo7g73ShD3qaI2PD-0aziMGPRKe8CP1Pl0xgCkJBfokBG-SDXBb3bCYrsg",
  ),
  (
    "ES256", "p256", "eyJhbGciOiJFUzI1NiIsImtpZCI6Im5wbS1wMjU2In0.eyJzdWIiOiJhbGljZSIsIm4iOjF9.WLFrFAzGVHVCP_FKc06yHEO5V8p7p89Wyflf9jo2ba1jwOZNGv7cMDtq3VjMIcA6bOqGsALzT25u1_3U2BB2yQ",
    "eyJhbGciOiJFUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiJhbGljZSIsIm4iOjF9.hSF0_9dx0uoiHaOS7kkc_cq86H32uco4z6crpRFJkpkUoFA8Cy1M_tA4cwLq-dcnuShzcth-nnGBXE9Kl5yMRg",
  ),
  (
    "ES384", "p384", "eyJhbGciOiJFUzM4NCIsImtpZCI6Im5wbS1wMzg0In0.eyJzdWIiOiJhbGljZSIsIm4iOjF9.43jtUB7YZhi4eUD0RaS1Clu04iRT3Nn7pYogQ8f81mSZrAnlLLGx6QZatczn6Rnalg3YeLR-jHLHUI_KbgX7NU0k4ppZDgCjCv9BxLl9l6JlLhsw7Trr_6vU4VbshPt2",
    "eyJhbGciOiJFUzM4NCIsInR5cCI6IkpXVCJ9.eyJzdWIiOiJhbGljZSIsIm4iOjF9.pa9ivrhDIW_vR-H2IkXYBBhcwPHEnzF7kDGEhclJq1CyLh-QCf5Pkh7sms3t-Dsp0I3k1pU53X0lWawUJCpXo78fN5_g54O5KQjq1EZUuloGInSsbT4dfztWkw4rLq0h",
  ),
  (
    "ES512", "p521", "eyJhbGciOiJFUzUxMiIsImtpZCI6Im5wbS1wNTIxIn0.eyJzdWIiOiJhbGljZSIsIm4iOjF9.Ad67SspzUCEysQnTaaCqKgR6iOaYpavxWL_dgtbBL9wWTkNiT5dVaPZTSnm0_hk6cjBtpzyKymDn0ypSpBmux50sAZ7anmAAv3L8o7JGzzT-Drv5gZKrctQq0a-Iqu1JmdidjOMGpvsNRQcSBHqnTvhhxjEgRJu7lc076lybRPSjAR63",
    "eyJhbGciOiJFUzUxMiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiJhbGljZSIsIm4iOjF9.ARIooF4LBxmcm5oMRnA9yc1waiT371o7W_X0UN8nY2gjNU9OkxOgprlBOl8PTYFsPhh5x1ae1_pN-Q4ZAeTVVFZhAWkw2CXqUdGLEOhD7nHtCfLTViB0F0oNn23_ty7MtJrJkM5q9ellZP_xmwFNf_38Sg7ZWskaVazF8DNxUVMvewW-",
  ),
  (
    "EdDSA", "ed", "eyJhbGciOiJFZERTQSIsImtpZCI6Im5wbS1lZCJ9.eyJzdWIiOiJhbGljZSIsIm4iOjF9.sjORzi8AKERl_YACNvERoS7U7IGE6CJMSfhYoVp69_9xFlYHuTvYUoAfrQOIHLQuWEwAltGElKPDEBfpz1PoAw",
    "eyJhbGciOiJFZERTQSIsInR5cCI6IkpXVCJ9.eyJzdWIiOiJhbGljZSIsIm4iOjF9.J2OXyEVgb_ztHakgI8HwHt_UpAOKAX4ituqL4GqvHXtg6jNV-leN9XsnaI7F04Z4jRVLZ66-y2p9KIapn2RnCQ",
  ),
]

///|
/// Effect Jws.sign and Jwt.sign tokens and Effect's exported public JWK: (alg, key name, JWS, JWT, JWK).
let effect_jws : Array[(String, String, String, String, String)] = [
  (
    "RS256", "rsa", "eyJhbGciOiJSUzI1NiIsImtpZCI6ImVmZmVjdC1yc2EifQ.eyJzdWIiOiJhbGljZSIsIm4iOjF9.A3QPjvrkZNHRT0faPII-4ShEYaVAP-K6zo7_iDpFivJr3jqSNFHHU5C1_A3O2PQULSHjgrsNcoE17aZlPEOxas2VAiycxJCdgIJQO3Bc2Di7USzx8Vz21Uw63xwrn0e4ywRKP1r3pDQVR8LYCS3GY-4O1qjvfH0Cmr0OEZNQDEQuOoaJInEMqghVIhlqzllBQRHINszwqfCa-JQ9kcFMqYdvOe6dZW0GFU2Dzifv8zF0ywV5d5EBoQn4eBtWkcFLIU-jj4cGEBWddfn4lixzo2Fdcrlx4kjJP2HHfrzVAVyTR-c4uGERCIuBRFwKFrVXukYQoq6nW2v-0ZLNaGetIA",
    "eyJhbGciOiJSUzI1NiIsImtpZCI6ImVmZmVjdC1yc2EiLCJ0eXAiOiJKV1QifQ.eyJzdWIiOiJhbGljZSIsIm4iOjF9.YYvvYXUl-1EHQRR6xiPXU4snA2WszlE9L-Q6sWwIEQi-2VFenzsumW2v58Y7PIsgGMPJCWalVVUgHes6T6B6TgQ0aWVsg-WEedr4wHoknDJr-mpznwKIv65rR61QQo_ny--Ynx3iyUKp9fpwQdBW6nLnG8aJwhC6iVtrI250juS6KHnWrPlcWtiI6P6Yt4F67qImWRBBQ7WMtQhu0dIu14H0zzY3Eyg7z87nIaecc39hut0ELAzI91clTUixc9uyKHWaBCf1FFilXuy723tHkvz0JV0zaz52R8rkCPAYuol1Mj5ntQj7hsaba2CQkiFJJDi82CrtfmhxejEDNVtyYg",
    "{\"kty\":\"RSA\",\"n\":\"xy7htv64QGC2NIM67OPpES02tX9E8UaZZ0Fvh2Ts-b68gxS_6zzrppaF4WzX1PJndnKwYxqBSKx14fdBQf1l-sfytOIcIr7Jep6KmXY0LREMOx-Qd8uB3RNx5t9YaeFbWfpwQ24HjYGB3zMlrLjtKWNeJakPNxZbBHc_qiWCqFZTR6HcN-vIiaQzyyBGhArLXMb60aR1G1IH3rq9d8C8JZLYoB-PoNxAx0THZl0udPcMB9fUh5xFC-3nMzE7tIdyKzcluUMBrQWhCJn63bd_eMv1LWrxsRSpmE6FrKp6gV5PzEN8GDoUcIJLPmjpECCik2MSFWREYqc1RAnaPgUPhQ\",\"e\":\"AQAB\",\"alg\":\"RS256\",\"use\":\"sig\"}",
  ),
  (
    "RS384", "rsa", "eyJhbGciOiJSUzM4NCIsImtpZCI6ImVmZmVjdC1yc2EifQ.eyJzdWIiOiJhbGljZSIsIm4iOjF9.viiIKhh36G2g6jai6Uwh4YL4bcuD1_mnIPdRQ4g6cfpHrz4zuqEqlr0U1VJMQO1bCOItajVAbagzTBgbiZCB959vgwfTNj3BsUKl3SVE3XEWDknCjTjFAgPoBjw0YUeXa9WE7zznmmMl_pxs00uCjlXYUKfGogBkOBxfRiyEM0TsGqnBP-tVUFQ89M4Yap0KVmCcfv-liIL47CW152tXbxLS8iWkJ2Ub9SKZHQwfD7ofknL8HqnO--GD635X9XfZXhDhDtcqTmKWSvYE-cJqeIXTBCpeZugYxf4fJaljLmJ_q9G_SExHb53_6ALkS1Q-PpweJaDadZKjLnqhc-dyXQ",
    "eyJhbGciOiJSUzM4NCIsImtpZCI6ImVmZmVjdC1yc2EiLCJ0eXAiOiJKV1QifQ.eyJzdWIiOiJhbGljZSIsIm4iOjF9.UTLz1Ij77vnUORVVyRpQ8jDUEByi1s9FPeS6HW-Hmy80Mc0pyxtvoUTScNriWBdgyHKNXB3q7ErW3E7RYVYUWEgFDkgb2WkIkPdbjcClyS2PF8yuq78TQIZnjt4kA1KV_A8N5tPhz1S8UCCeGv-ymBdghIUW0ADB1lOKLtS3pLuNtW6lLW8tJXt0FdIB50lf5Z772lsfAvILmCXNK2Uc4IoD3SekEov-NMOuKimZyusu8f3r-Y0aP5Z0oDoWsBGsO-Q1_BiHwkIXLs78c4T0frZHz7FpcdyiNJlJDfGoo1QuUPdjVvzyzcYO1O4AL6vPbI84b04ihWsu5ksn6jPsPw",
    "{\"kty\":\"RSA\",\"n\":\"xy7htv64QGC2NIM67OPpES02tX9E8UaZZ0Fvh2Ts-b68gxS_6zzrppaF4WzX1PJndnKwYxqBSKx14fdBQf1l-sfytOIcIr7Jep6KmXY0LREMOx-Qd8uB3RNx5t9YaeFbWfpwQ24HjYGB3zMlrLjtKWNeJakPNxZbBHc_qiWCqFZTR6HcN-vIiaQzyyBGhArLXMb60aR1G1IH3rq9d8C8JZLYoB-PoNxAx0THZl0udPcMB9fUh5xFC-3nMzE7tIdyKzcluUMBrQWhCJn63bd_eMv1LWrxsRSpmE6FrKp6gV5PzEN8GDoUcIJLPmjpECCik2MSFWREYqc1RAnaPgUPhQ\",\"e\":\"AQAB\",\"alg\":\"RS384\",\"use\":\"sig\"}",
  ),
  (
    "RS512", "rsa", "eyJhbGciOiJSUzUxMiIsImtpZCI6ImVmZmVjdC1yc2EifQ.eyJzdWIiOiJhbGljZSIsIm4iOjF9.LpXQaLsgf7ZpHlL4fqL4lH67H70X9qmLgbmN7HrNdmq8ixiM2nI3ZwoYzXcXXBwS3LxPeuKKuPaCwVbRKu2OzV82qXaMQzLzs4GtW1KlpG-KpjLNmKJ1maTWvbtw7_cFNf6O5fp4E-sqtQ9I3tz8XwwYZqHX4h1TTEtm9QJ3DqIaRD7qZ_LoTzOHT5-A4dP0rFfK2wHGyIzy7-I3k1nc8BtCHqz6ve4QV9SZLa7CRNJ-YVNAXAs1vsjL5YTIi1N--Ttbz0swL1jrCsYaAGDHCYSefSPzjdtiqRO56T_2EKWYdAcSNUFEKWjURicoz0B6mCkzs7uJh3F7ayoYxHP02Q",
    "eyJhbGciOiJSUzUxMiIsImtpZCI6ImVmZmVjdC1yc2EiLCJ0eXAiOiJKV1QifQ.eyJzdWIiOiJhbGljZSIsIm4iOjF9.a2tS739siUNYcwKUrGwrl0MpRmiwKAvkZGba1uUYLrdT9rbdrpTrBHYLVcHIs77bPvh1_Lz0n9CXBQWVJGzmex8auu0NAh55BtGJkMaL2KP-uWHWAfFx3POLeTEQBIC3xppvQzMLNHL_NAIzDVDbx7dXwU3lgKfvo-OVwxuTb-LsU3n5jQaFkZs1zTdGa1vl55JUeahI8qR7eWA8d9k1UQi6-I6zGPndjOKZW1qOCEXAdBlfqvkBjXQqpwBMEWL3RIRGRYSdr8O8_AzIhuoqVfccTZFaAK72aTNDarNEqa7SMtq8MY0AX9lwA4W5MInpCVUa0Y3rH6k3e3pCXFzcoQ",
    "{\"kty\":\"RSA\",\"n\":\"xy7htv64QGC2NIM67OPpES02tX9E8UaZZ0Fvh2Ts-b68gxS_6zzrppaF4WzX1PJndnKwYxqBSKx14fdBQf1l-sfytOIcIr7Jep6KmXY0LREMOx-Qd8uB3RNx5t9YaeFbWfpwQ24HjYGB3zMlrLjtKWNeJakPNxZbBHc_qiWCqFZTR6HcN-vIiaQzyyBGhArLXMb60aR1G1IH3rq9d8C8JZLYoB-PoNxAx0THZl0udPcMB9fUh5xFC-3nMzE7tIdyKzcluUMBrQWhCJn63bd_eMv1LWrxsRSpmE6FrKp6gV5PzEN8GDoUcIJLPmjpECCik2MSFWREYqc1RAnaPgUPhQ\",\"e\":\"AQAB\",\"alg\":\"RS512\",\"use\":\"sig\"}",
  ),
  (
    "PS256", "rsa", "eyJhbGciOiJQUzI1NiIsImtpZCI6ImVmZmVjdC1yc2EifQ.eyJzdWIiOiJhbGljZSIsIm4iOjF9.ZejRrPfme86HOR7FLN0BcgDgt5m03q-pKj6CpedCjU3A_N3_O9qxFOWs1HZZelmz_5bs2S0jJ9t8t7wtX9x_UV4SU6ugPbIpn_KX2RwGqe7y46YgBg4F4RP1QPW2FzUQ83a0NFSLJATr_pqevxabf-CwQI2LyRR5nVZ2AtXJjAd6jAtIZADSURYAFW8JAqL7u8FfdeUfuRSyNXX7mCyuzdS5uhgXsf6iEkZ04oAISS_F8bgFDwSFinwjhQvMhdiaugxuUxYCtH7z8yH0CgPZaWsmtrUbhqj5stFUlIGwxRArnXHC6YP1FnMSqzNY_6ngNHknkAVEhNM7nEr2KG5VQw",
    "eyJhbGciOiJQUzI1NiIsImtpZCI6ImVmZmVjdC1yc2EiLCJ0eXAiOiJKV1QifQ.eyJzdWIiOiJhbGljZSIsIm4iOjF9.HHK2XcJMoQ7KjZ-UaqJAxuRkjCvDPLdnyY-9bcx4Sqqv8QD9T46BfbG0VXKIJB2TRsguvj5iDkpz6uQdWJ2Y4ywij9oKyBaNqjmUgUKrUSF2r_vDb5lFIgR096vazoM8KrCYyh3S_iUnDuYl6B6QV_2t1tbyk97f1A3XdqvJQSm6flfkBDBuGmy1b9OAMpdL5Hc6r56Iq2FtIhslaoaKI4dg2vCk6BtEqpCYibSevJYmNuKPcqrHLyEQ_sIEYb40bISsRhxynq2gBZ3IfdwQxFfrNmowPIWl7Gn6Ga0tdlB2qNUM3bVkBqhm1OGZZf37PujrWPxW81XNlXOySVKxEQ",
    "{\"kty\":\"RSA\",\"n\":\"xy7htv64QGC2NIM67OPpES02tX9E8UaZZ0Fvh2Ts-b68gxS_6zzrppaF4WzX1PJndnKwYxqBSKx14fdBQf1l-sfytOIcIr7Jep6KmXY0LREMOx-Qd8uB3RNx5t9YaeFbWfpwQ24HjYGB3zMlrLjtKWNeJakPNxZbBHc_qiWCqFZTR6HcN-vIiaQzyyBGhArLXMb60aR1G1IH3rq9d8C8JZLYoB-PoNxAx0THZl0udPcMB9fUh5xFC-3nMzE7tIdyKzcluUMBrQWhCJn63bd_eMv1LWrxsRSpmE6FrKp6gV5PzEN8GDoUcIJLPmjpECCik2MSFWREYqc1RAnaPgUPhQ\",\"e\":\"AQAB\",\"alg\":\"PS256\",\"use\":\"sig\"}",
  ),
  (
    "PS384", "rsa", "eyJhbGciOiJQUzM4NCIsImtpZCI6ImVmZmVjdC1yc2EifQ.eyJzdWIiOiJhbGljZSIsIm4iOjF9.dCiPYgrMBe0TWIalAxRFsCRDLDRatIhDKijlnyPtJDH_EBIc6FJupn31NaV8lvvnZ7I10ZqnIOKe1pwkyg0O6uQVsEslvbgJRcqHTQ_FZL1Uo4x8VmbYaQJ7ffqxr60YPc_E6-xLMALAtHQt9uT4F2NGy9jISG9IglA06A7On-iwd1qbDLn-8NB6-lgoVwQ3TI2lVHW941vC5cjmQzhCCo5IMcjvfi60IUj0tEHgu4Wmhat10Ubp3ZjbhOV0n324NJKyOKnW16apH5ZwYV7OCtIMkZ3Gv3BXuMU3wF_7Z_vYNVBWyN9u8FD_ZGW7Dybrz1ExBeiUqpYHORS_DbHNnA",
    "eyJhbGciOiJQUzM4NCIsImtpZCI6ImVmZmVjdC1yc2EiLCJ0eXAiOiJKV1QifQ.eyJzdWIiOiJhbGljZSIsIm4iOjF9.jUqxOtESlrdsETNP0lEtxZIsouXRob3y5eoh5GXDteYsWAeXRIGPk8B3F37-f40ezAl9gGlUsX79ZWGxCXI3hXS-0Bk7vTYTehhvbkngSkdeVmjyyfFGTWphx4GYzKtKZjASc208mDP_qzkadu17KGTlvzhKP9ccftdMN7FdWvj6ZMzTZs1sYimGOe2G_koQdUKGzwUyj-9-uFbTvmDP6cIgFq2dymlukZ7IEzgIT_HP7OjguI_q5SKShiIejjrsWb56SJCslFPnC9zXinxs3z7g9Qjya_xURgWJaEOE73MHwee_kJvWnRU_GPrHd0fos9o6b0IoLXHOS6w50CxDUA",
    "{\"kty\":\"RSA\",\"n\":\"xy7htv64QGC2NIM67OPpES02tX9E8UaZZ0Fvh2Ts-b68gxS_6zzrppaF4WzX1PJndnKwYxqBSKx14fdBQf1l-sfytOIcIr7Jep6KmXY0LREMOx-Qd8uB3RNx5t9YaeFbWfpwQ24HjYGB3zMlrLjtKWNeJakPNxZbBHc_qiWCqFZTR6HcN-vIiaQzyyBGhArLXMb60aR1G1IH3rq9d8C8JZLYoB-PoNxAx0THZl0udPcMB9fUh5xFC-3nMzE7tIdyKzcluUMBrQWhCJn63bd_eMv1LWrxsRSpmE6FrKp6gV5PzEN8GDoUcIJLPmjpECCik2MSFWREYqc1RAnaPgUPhQ\",\"e\":\"AQAB\",\"alg\":\"PS384\",\"use\":\"sig\"}",
  ),
  (
    "PS512", "rsa", "eyJhbGciOiJQUzUxMiIsImtpZCI6ImVmZmVjdC1yc2EifQ.eyJzdWIiOiJhbGljZSIsIm4iOjF9.eNpRyKObxHhkBwNoFR5WGQw0IqjqKkQ7mvSBxIQJMbso-l3Eax-5-BXTDua0uLo62r-fp1fumJyHGUebXKI2hBZMmqv20gfyx2WmCWnzS5IaVWAAtuLn3TXelIMqBrtOK3-UAgFCX4BGsUdVtNu5U6OAqJ2gLuQcqBkiKgM68-ERO90PRAhzlL25F5u1CVzR4KxpcnoI1n_vo1DT1JN3jQ5HMhKEJ96dOSZoSaJqdN1mpO6bOKvMH-hWCHVJas34AZmIg6p72szouE_DRxxL7AdIKoF0kMhs0wJJ9v2xW5tVAz5QF2uD9D1jBsJSvxBwlvsFx7UotuCLGRa7kIcsqg",
    "eyJhbGciOiJQUzUxMiIsImtpZCI6ImVmZmVjdC1yc2EiLCJ0eXAiOiJKV1QifQ.eyJzdWIiOiJhbGljZSIsIm4iOjF9.BG5RGjouqAhhqHBJLUcd71pjKJcDg_zcXTNdkkGjLBUp64hr8RZ5FeAtav4RF3IxUbNEsaYVD1AHeyhYQy2ssgmwalH81GAoyP18-eMP9UM9cg4Nu1OAJYx2iT7wW5Sn87XBPufJzi20KXX7rFE8y2dmjYeGXCWTG0syxETUflFoQFyFtosgUtMmuVo_Nq7NSd3pvTJfzyhRfR9WvlLlo0N9i1DbFlRStfT_HQZrvZlNJcJQ9OMUWXriSNNxJzCkgCaBM_zVDKnVh4-Km-1ZQtwZZaGSEE2nlWjNcEj_KpMcvN-BcJdizcfYnWIULHWn0NTQioVig0PVQFi10Cn1mA",
    "{\"kty\":\"RSA\",\"n\":\"xy7htv64QGC2NIM67OPpES02tX9E8UaZZ0Fvh2Ts-b68gxS_6zzrppaF4WzX1PJndnKwYxqBSKx14fdBQf1l-sfytOIcIr7Jep6KmXY0LREMOx-Qd8uB3RNx5t9YaeFbWfpwQ24HjYGB3zMlrLjtKWNeJakPNxZbBHc_qiWCqFZTR6HcN-vIiaQzyyBGhArLXMb60aR1G1IH3rq9d8C8JZLYoB-PoNxAx0THZl0udPcMB9fUh5xFC-3nMzE7tIdyKzcluUMBrQWhCJn63bd_eMv1LWrxsRSpmE6FrKp6gV5PzEN8GDoUcIJLPmjpECCik2MSFWREYqc1RAnaPgUPhQ\",\"e\":\"AQAB\",\"alg\":\"PS512\",\"use\":\"sig\"}",
  ),
  (
    "ES256", "p256", "eyJhbGciOiJFUzI1NiIsImtpZCI6ImVmZmVjdC1wMjU2In0.eyJzdWIiOiJhbGljZSIsIm4iOjF9.I9xcCwXBfQ2WiA1IP86noJ4C9Op9qfiA01ACTx8GkbkrFBzx1JQhAR23G84WrnfeQlCSWKuoDIho7Ze6_VmXiQ",
    "eyJhbGciOiJFUzI1NiIsImtpZCI6ImVmZmVjdC1wMjU2IiwidHlwIjoiSldUIn0.eyJzdWIiOiJhbGljZSIsIm4iOjF9.UOopnarsqZOE3v8mk_8HADMPWx6b3UgOIyeZe1yjDhpcqkGDkLneOLlJn_lyMfkNUYP4_-7sr3tNI9mcNmfd0A",
    "{\"kty\":\"EC\",\"crv\":\"P-256\",\"x\":\"5sspLuQ150W_0sxzk-PhrDmsjbp6nnBob43IPo6_mPU\",\"y\":\"HqKqDgW4bA6n0QaqGhpV4HVJxHitRkwbAc6BQxNBBfE\",\"alg\":\"ES256\",\"use\":\"sig\"}",
  ),
  (
    "ES384", "p384", "eyJhbGciOiJFUzM4NCIsImtpZCI6ImVmZmVjdC1wMzg0In0.eyJzdWIiOiJhbGljZSIsIm4iOjF9.7RHXvs5Es114VAu5ptzRWEmfBUkypxHsAgcEUuQN352k0NoQfc8BeuRN5JD3D7C4d81Wv7290p_PivcSnrghIGVn-TnvwbxOZ8mT-4Mf_RzfSpmQ_AjIvoTgSGhtl_iD",
    "eyJhbGciOiJFUzM4NCIsImtpZCI6ImVmZmVjdC1wMzg0IiwidHlwIjoiSldUIn0.eyJzdWIiOiJhbGljZSIsIm4iOjF9.OETQ_h8ZvxJq33CzbPgP15ulrACRz3BVMwV_oxJkNANEZgNEvtIFdGixUd0mvfBJzJqukdg0sGWa4KuAZU0qsyD4J6DFRaovLV5uC28a1SUoRqIPccac78pcXbJecWde",
    "{\"kty\":\"EC\",\"crv\":\"P-384\",\"x\":\"TgDsutVGT69AJbEiGmX2NOLiSH121beSH5tXFyXUEdBUMdLLr5qj3IN3A-wv_PKN\",\"y\":\"Rvmx8BaHNQzciBrq0eYRy38mFMX5XmX2cGH4nXsvbRhKgLygtwt-t6IA2IVFuf5F\",\"alg\":\"ES384\",\"use\":\"sig\"}",
  ),
  (
    "ES512", "p521", "eyJhbGciOiJFUzUxMiIsImtpZCI6ImVmZmVjdC1wNTIxIn0.eyJzdWIiOiJhbGljZSIsIm4iOjF9.AZ5piLzi8qE_bzpCryHveJOS6uFe1r13tK1W42WNeh2oSIlMTqh803-9BYvB7TkVnZEuo0J3IX8Eoxmzg_kPMyGWAAtLXTzvT7e-BVN5pL0IiohF21SN3Jt_ac4Bysrnfho9oaVSOnvY1OvIOCvosmXIDZYHl1juuMWkcVqlg9ojWc-e",
    "eyJhbGciOiJFUzUxMiIsImtpZCI6ImVmZmVjdC1wNTIxIiwidHlwIjoiSldUIn0.eyJzdWIiOiJhbGljZSIsIm4iOjF9.AJu7oIfFkpaozvLPDQePcGZsC4xYz_Xp1ubvH6od1UWopi-dXIKgyHnKCDhrhQiW6HQXUDnU5mpXw-gGaLG2Tx49AYap4vkFTQG2BNq0wKMg1WXJ4FU6uF6ngvpqMRy4qC-uBPeGAq9y_XYrH25N2ogjoSC-AsP9Ltgu8hplzKIjQfho",
    "{\"kty\":\"EC\",\"crv\":\"P-521\",\"x\":\"AKSiTYQpqQQXu04tJbWxIcmD_uIjqCHzjCm-CDJ_3USipcO3DO3ALj6ZTj_YuVK8npcVWhD9SlG1C0RgwNSIkhW_\",\"y\":\"AQEYUS1O6g1QL7l4hBKnysIQ0JkkoAs5HoMKjua6IlGf9t1t7vPoi0BZDpGm118CQdvHzO9pC5A3ctyShzQPkoiz\",\"alg\":\"ES512\",\"use\":\"sig\"}",
  ),
  (
    "EdDSA", "ed", "eyJhbGciOiJFZERTQSIsImtpZCI6ImVmZmVjdC1lZCJ9.eyJzdWIiOiJhbGljZSIsIm4iOjF9.Gy7F76o9zUzD4h4uMdkpkK_YkQiVRKREv02FOK8trI7oveXRSZFcsK8NYbHafOVS625j9BWTf737VNZoml5ODQ",
    "eyJhbGciOiJFZERTQSIsImtpZCI6ImVmZmVjdC1lZCIsInR5cCI6IkpXVCJ9.eyJzdWIiOiJhbGljZSIsIm4iOjF9.S3Q6TshvzK5ZQcUWkNC4194oMnFb2N-2DNsDfIkr_BR7UWwOetLUkxpZO3Ok2lrfHGP8XIK7fkevy06Eti2-DQ",
    "{\"kty\":\"OKP\",\"crv\":\"Ed25519\",\"x\":\"0qBcsqDHDxghCJVFVLAu_ml6hoK35lrRgNXt1oRxIbk\",\"alg\":\"EdDSA\",\"use\":\"sig\"}",
  ),
]

///|
/// jose npm CompactEncrypt tokens: (alg, key name, enc, token, plaintext).
let npm_jwe : Array[(String, String, String, String, String)] = [
  (
    "RSA-OAEP", "rsaEnc", "A256GCM", "eyJhbGciOiJSU0EtT0FFUCIsImVuYyI6IkEyNTZHQ00iLCJraWQiOiJucG0tcnNhRW5jIn0.Gvip3gRdnuvHMKh4d-DCK6PkIw6nR5EMVfDaaBQ2hL-Xj1cS4GJ736D53X7bFeMXrfB6RN6uKim32Yqn01KeI2anfCVSrNOu3fyTu5OEYeky36J-VayoE---fo6qbVMyPstjnxPOkJhOe_3i0KpdKNZnF0VdIQR_XXNnPXvTGdixIFg4FBBuaFPlcgoUfDUf5xtCXOPy8ybWWXvsAGo_hjm10gBkNvszjGVCNw5DGDG9N6zUrMu580dbn8INXl8VkrhJ_GizI4aoRsJL7HUBJo3FJMOyCMLOg1vPXFV_sjFFfbtEq-Er3ESSdoiWfhcOXYDihgOiWjH9Yw1Z3G62jQ.pZZ2s25O7t3eL_PW.jhqEPBFmcEfBbo7Q2_WCcZF0bBA.MKrrcGd4WVmmzKyDYkHP6w",
    "npm RSA-OAEP A256GCM",
  ),
  (
    "RSA-OAEP", "rsaEnc", "A128CBC-HS256", "eyJhbGciOiJSU0EtT0FFUCIsImVuYyI6IkExMjhDQkMtSFMyNTYiLCJraWQiOiJucG0tcnNhRW5jIn0.gT60Ot2-M2LxDnMcZLAvQYoOeqbca__hkihKqgyi5JYauum2Yz9PHYaJ8WDpP1XO0KbgsP1iKo1WD4fTZBhg2Mf0D4pJ9GBwdk7Vhwu9Nkr5u-WobqHcEhOjiOWjpMLt7NRTcKNmbUcU-LWZQUxMbM6rI1Gq2cLsif7_Zsi3K6j7_Nc_F0Km8MBkS214hq40MLlbe1cpwQHhh-v0_UEu5kaNRb8gGtJobNlK82Y31jt1hPstHuC84xXaE_Oy96OO2PkgBx1e8OTyshUFoxNuHUShvrPSqoUR9SC26mOq3gcNdQRLrVy9llurTJhiVQPJGng0Iu3sv0GxYR5ze83RCA.e16IOAJiGfW1Wdkh05Aiwg.jwiLP-C4ABKqslHXGSKlFicTznResn9g39jQ3ChnWA8.jU_ODY6YPUP70Cilm43Kcg",
    "npm RSA-OAEP A128CBC-HS256",
  ),
  (
    "RSA-OAEP-256", "rsaEnc", "A256GCM", "eyJhbGciOiJSU0EtT0FFUC0yNTYiLCJlbmMiOiJBMjU2R0NNIiwia2lkIjoibnBtLXJzYUVuYyJ9.RrjF4vx8sILkiQa_3AcXnZFuc2x2KZCChVBDFVctKV5lcjZeFFPvyvPoqfzBCCDY3em4PsNbLFjUUBBm7ze8tKQ-V9reOI7ka_LQCIQyXadnOPLd8mUCbdWpO02hCPOplpVzDdDfnh-ar9_mh19bRREq5-OARoYfEuyzRdV_GVRsRdSJgG3i8xR9Nm7g3cNL89RXveMI-s4bQr4BQjLN9DzSC0AXeRNBO9fhpNQ8HIL_Tn2P3m0PQ3xv6Q5KJ0LPEghv2C8164k27qhda48z11Le3ycXNcUlPBfEaJkHgE5MYuMfrQRpcQUJAy6YOAVRCbsJd7gX2YZaxCYR6O94qQ.PLClkEFb9nI2FUTm.VoEXz0VlXAEa70UBBv-8Mbu7T3rvJhBK.fTtJStoEooijk1ytOsvSSw",
    "npm RSA-OAEP-256 A256GCM",
  ),
  (
    "RSA-OAEP-256", "rsaEnc", "A256CBC-HS512", "eyJhbGciOiJSU0EtT0FFUC0yNTYiLCJlbmMiOiJBMjU2Q0JDLUhTNTEyIiwia2lkIjoibnBtLXJzYUVuYyJ9.mxUYpQFwE9eNdpPzMTpHXYp76-NT4EvvlHNkiOEIOQB-AoutFKJ3-owJkqK3GyO5ZWJ030NF0Y9jHy_kQZOt5Q4kOfvJtidXnN6LAMIhLFBSewYJMtXBRkZZH6jeNfCYhFPWs6IQs-Hf3HCFzzEwtmpyADzJHkDbZnRvFJZa8sdx8cPa0STautNkxdyzxmKAeDNSJ4SvF57J17hrOlRmtZA5G5vUbmEbfQrZj366jyTVGqQTJY-reD_hmRY8z6WI31eUb-B0Rvpm7klK6u_U7vq4VjnKkP65RwPbVELvC0lIJWMofNidfK2lcX3KT0vSus9JD6NKxjNACgK5Ky-C-w.BmYYM382nzmOf2bAKvRG0Q.K08_pn2RGJAaB06_KRauBwBWlgGrrMUauOGWzxgv8Rg.5PdaDghAqeyx9gO2G3M3OtSVVWxZW1rewg-sNsJAIy8",
    "npm RSA-OAEP-256 A256CBC-HS512",
  ),
  (
    "ECDH-ES", "ecdh256", "A256GCM", "eyJhbGciOiJFQ0RILUVTIiwiZW5jIjoiQTI1NkdDTSIsImtpZCI6Im5wbS1lY2RoMjU2IiwiZXBrIjp7IngiOiJQRlpMQ2hEMkpZUWZCVzdsaUQ4S20zYlp1RGJza28xVnMwLXI1TGxfWlFvIiwiY3J2IjoiUC0yNTYiLCJrdHkiOiJFQyIsInkiOiJOOC1DeU5vRHVuZnF0SFJZNlNWM0JZUnQ1TkdZRVUxNUxiTnEwUDBTYngwIn0sImFwdSI6IlFXeHBZMlUiLCJhcHYiOiJRbTlpIn0..z0EgQhAd5-aBDcHg.P_0o-H-FFvLabcH6NxC0yYrrkA.4r3YufM-02ebMDAMbxfTDw",
    "npm ECDH-ES A256GCM",
  ),
  (
    "ECDH-ES", "ecdh384", "A128CBC-HS256", "eyJhbGciOiJFQ0RILUVTIiwiZW5jIjoiQTEyOENCQy1IUzI1NiIsImtpZCI6Im5wbS1lY2RoMzg0IiwiZXBrIjp7IngiOiJZZF9pSlpoRS1LM3RmQ1duOGc5Zkp1ZzlFdkhCTmgxYmxyTkozTmV4QTFjQmw4OVpfVVhGdk9vQVlvdDYwVFZyIiwiY3J2IjoiUC0zODQiLCJrdHkiOiJFQyIsInkiOiItQlRqMWxxNzdIcWgzM3FqV1pjRVFZN0s5aTlIRU9mMXZPT1lvcFlWaXE5RE10X253ejBmUXhXU2t6N3ZGc1UzIn19..OJ0PwPrOSWa8fP4Ml7Z3Ug.dQeReaaJ93IMRdkZJycBnpTBYJHsahVTAc6gwFkw5rI.doVAWejFhzznnAoGrX1-qw",
    "npm ECDH-ES A128CBC-HS256",
  ),
  (
    "ECDH-ES", "ecdh521", "A256CBC-HS512", "eyJhbGciOiJFQ0RILUVTIiwiZW5jIjoiQTI1NkNCQy1IUzUxMiIsImtpZCI6Im5wbS1lY2RoNTIxIiwiZXBrIjp7IngiOiJBR05iZFR6NUw0LU9ONUZKbWJVTTRTZm1UM1F0SUN0NVhUTzFyNXdlSVBCZ3pfekxBeXItOUFUelNUNDVCem1IMDBHVEh2c05SZG1Qb1M4NFZIeWlYaHR0IiwiY3J2IjoiUC01MjEiLCJrdHkiOiJFQyIsInkiOiJBTHh5YzFSWGRFN05nQ3Fob1hDVGxlNnFBdW5jZ3hEN0s0N0NJSlB3cDRjNHEyRXRDZ1JpcU95dGp1Vm5TYXpzT2dOaTZMUnl4bnBhbnNVaV9wOERiYmJEIn19..3KNC-p1p5-699ncSQBDiwA.aBxkdRx4urtPfveZm6X7-Bl_N4KfV5uQ0nWhygXUm9A.AWJP0Mh3OPn1dAPrNfPSTH8s231tIFRZ3SL2cXmml0o",
    "npm ECDH-ES A256CBC-HS512",
  ),
  (
    "ECDH-ES", "x25519", "A128GCM", "eyJhbGciOiJFQ0RILUVTIiwiZW5jIjoiQTEyOEdDTSIsImtpZCI6Im5wbS14MjU1MTkiLCJlcGsiOnsieCI6IkFnTlM0a1g3b3RMR2pMd3BQX1h1WHNuX2hGVE1jSlhsUmlaenU4RDhzaWciLCJjcnYiOiJYMjU1MTkiLCJrdHkiOiJPS1AifX0..Susy3cfkReqj5dMz.Dl5K0a0_k5Q3cnJgBA7D0OsZLQ.azoZCHw7Bckw3Cjle5aVFw",
    "npm ECDH-ES A128GCM",
  ),
  (
    "ECDH-ES+A128KW", "ecdh256", "A128GCM", "eyJhbGciOiJFQ0RILUVTK0ExMjhLVyIsImVuYyI6IkExMjhHQ00iLCJraWQiOiJucG0tZWNkaDI1NiIsImVwayI6eyJ4IjoiN29GaVlGMVN2V3BUa3Q4em1ZN01ya014QllKbUxqS2daSm1LRWdqTzY3WSIsImNydiI6IlAtMjU2Iiwia3R5IjoiRUMiLCJ5IjoiSnZuODlmQUNPLU0yRWtuQmk4a1c0NkxPelY4aHB4TnhKNmJBRUV5RGtWNCJ9LCJhcHUiOiJRV3hwWTJVIiwiYXB2IjoiUW05aSJ9.En9xwRKixO_Mj1xEHi7O3GFL4vK0c8r5.F33AyWXcri0JP_AW.dk8QOAnD15sv2I6O7aBu5U26vwSFl1YR-T4.ecarGs-qujbrJvGxlxnxHA",
    "npm ECDH-ES+A128KW A128GCM",
  ),
  (
    "ECDH-ES+A128KW", "x25519", "A256GCM", "eyJhbGciOiJFQ0RILUVTK0ExMjhLVyIsImVuYyI6IkEyNTZHQ00iLCJraWQiOiJucG0teDI1NTE5IiwiZXBrIjp7IngiOiI2TkgxcTNaY0NZWWRBdTBUZDB4ejJHcWdGaFZlbHBTR2p4Mlpla2I5YlFVIiwiY3J2IjoiWDI1NTE5Iiwia3R5IjoiT0tQIn19.vWlN326NcB1wo5JYo3XoOCTnW0lRoUxL5NPvipe_PuWFdcqykPsTYA.YWmz0qYSYN_hnANh.KZky_lwSXgGqCwbiTx_efW7p_8nRuzGvI9E.NOsIJRSUIMLR_cWfYbop3w",
    "npm ECDH-ES+A128KW A256GCM",
  ),
  (
    "ECDH-ES+A256KW", "ecdh384", "A256GCM", "eyJhbGciOiJFQ0RILUVTK0EyNTZLVyIsImVuYyI6IkEyNTZHQ00iLCJraWQiOiJucG0tZWNkaDM4NCIsImVwayI6eyJ4IjoiMV9GMWFhcmJtalhlR3NTTm9ETzZhcVpVeHFlbzZFWXFqMTJSZkFJOXlUOEtTdlMxelo0alpoU2wxS1ptQkM4MCIsImNydiI6IlAtMzg0Iiwia3R5IjoiRUMiLCJ5IjoiOWlmOXprQVNKbjBxaEtSMnhDOWwwMG9Cd2U4UUYyNzBBOEY3TWtmcVg1bkJLMXlNUFltOHhETnphbTUyNUlidCJ9fQ.RUqkSMROpn8rD7JKV_Vw_h7Q_YRISB6dStH0ZqmcrL7WJtr7OHXNcQ.zozXaijK-IPEawRM.UXLt8WHSsbopf2R2V2IO0jc_sOGETCfWwH0.mNdV_Oi5AB74UU7TulEqtg",
    "npm ECDH-ES+A256KW A256GCM",
  ),
  (
    "ECDH-ES+A256KW", "ecdh521", "A128CBC-HS256", "eyJhbGciOiJFQ0RILUVTK0EyNTZLVyIsImVuYyI6IkExMjhDQkMtSFMyNTYiLCJraWQiOiJucG0tZWNkaDUyMSIsImVwayI6eyJ4IjoiQVhPQkw1ajBmV29XeTNEV25ReHFualc5QWNQT20zQ0ozbGJYc1VGMHQ3eFFCbjFRWkEtOU1YQVRTcDhhdEQ1WlVvazg0ZWNkM3E5U3R6YkRGeW5zSWgtRSIsImNydiI6IlAtNTIxIiwia3R5IjoiRUMiLCJ5IjoiQVB0RDM1eWkwb0wzd1h6b09LRW9OQlN0R0hjSzN3THZFSDMwYlpGN2I1R2taMzZram0yN2l2M0VLTzMzV1hwU09kTHE1RllRczhwc1NZMjJ4allhbkNpZyJ9fQ.uubSytg5wKZdSV-a9ASHc9yrNInR8Nk09wr4OAlSqWzo6YquAj3S4Q.vAF0sNq_PsaI0uqPT1_Lew.L5AYCgWiLFoV__dowrrD0ftVt6wTKxcq5JFIs_RWcejHsPgmXSfn4pnA4IdG8G_T.ItJnevgVZrTeuhDhGXQ8sg",
    "npm ECDH-ES+A256KW A128CBC-HS256",
  ),
]

///|
/// A 1024-bit RSA key (too small for JOSE): (public JWK, private JWK).
let weak_rsa : (String, String) = (
  "{\"kty\":\"RSA\",\"n\":\"tAYw5MmjfjZ5OTIX87iNtRgRsM13a0hNBoT74c-WBXmpT-SxZhfb7aUDasQdddU1OD5JKPyQk8FSOv0WCcRcdbuZ1Nex3waT4zmsVve8HfuvYDKWsDQmlsNOOQ2fN1VlrfmKZ6wuLo7jDV072CZASvzMollkCENODc6rcVbmpv8\",\"e\":\"AQAB\"}",
  "{\"kty\":\"RSA\",\"n\":\"tAYw5MmjfjZ5OTIX87iNtRgRsM13a0hNBoT74c-WBXmpT-SxZhfb7aUDasQdddU1OD5JKPyQk8FSOv0WCcRcdbuZ1Nex3waT4zmsVve8HfuvYDKWsDQmlsNOOQ2fN1VlrfmKZ6wuLo7jDV072CZASvzMollkCENODc6rcVbmpv8\",\"e\":\"AQAB\",\"d\":\"BylD4qX-wfOKyPKsLz7FLFIDyiOyP2tF3R-HIYlvb1JSoOH5CJWkYwSwaRvaDCjqEA2yPVYmrin_imcs7ECKaPdcFBUzNFSd6XNq3v-7rESInrH_VTC3T-FXsL4OIRwC3tXacZfLWZiQEdbuJQenhfHmRajz06POh3s7pSiqmgE\",\"p\":\"7maIn8V-VYol74ZuRhNg3FzW6TrY_WHR4O0yEjNtCQtJ1PCITmEMuSxpgCq_gvjk2mArVL5G8y4Q6Qjs6Y_j_w\",\"q\":\"wVBrOK5D1tH072Hd1T0dVdU21qll474hncgHGvR26kGP904FP0SAaEGl09Z5-I7T4Jw7Y_L6Zsq5dXszL_09AQ\",\"dp\":\"Dl5jsa2HlcRD0RH7J4IXfnCiC2Cen3b73WCueeZblgX2Jz1wGblDuQ1yNmVdMZmqwXa2Zd8qC5IlNsZw8QrZJQ\",\"dq\":\"IstqwST8qOnZgEzJNNxvL0fVOwX6hOdv_YpHXR6rWLa8RvMQFrcptZo7UsnD4m0yzbbRKchOMbpDb1XhfL3EAQ\",\"qi\":\"IZMwiXmBTob59CWKGFQahZrmbLS4AwnE64QL6_xTdmDcQDWkEdep7Bkv5HLWCwf38g2N_f8WdI5N9Pf1dijXzQ\"}",
)

///|
/// Tokens this package produced with `seeded_random`, verified (JWS, by jose npm and
/// Effect) or decrypted (JWE, by jose npm): (alg, key name, enc or "", token).
let mbt_tokens : Array[(String, String, String, String)] = [
  (
    "RS256", "rsa", "", "eyJhbGciOiJSUzI1NiJ9.eyJzdWIiOiJtb29uYml0In0.ADEiKT-t4lKau_kbHhoODgJntdrCJb4fPI22FwubHfgbotYLUTFcyM_kfJzkhPHkcHN-FrdtnaeZSoZow39vatMtHImAryeS7Ro3YpKqHucunqALDDrjV_y9zfalwYI3PdeCaUiPbRz5IdyRfTBvowdwQtVInk4nInAC5p13D5o_AouKyurAXVzCSb3vqW4vdsoTmVjU3qK4qalw_PMWGyCfUowQ2Stu3fpg3Ip_0VbB7YRX6KRa03wuQrnc_XYDW2d6Kw7CMqYg5ebiMGvr3oj_T1HBgCgFmV5_sv8Svb_CAQyyCy2qH31h7XInuDN_ZW7i4z4L_we1_LamSzk0Xg",
  ),
  (
    "RS384", "rsa", "", "eyJhbGciOiJSUzM4NCJ9.eyJzdWIiOiJtb29uYml0In0.t1j06FJ0c4g4WiS0kr-0PIABrMwnjSr1caYuOg8FGrXG8o3F_d468IJ2WgYxT8FOSfn6I9AqVRP8_b5mXN_VPwblzdSj6Ws4zPxnkOR_H0cOjfBQQUHyFPwOBDBKMCVjKIg_iChHyPN3_oYP7-qabKifAudI2Zv7zUSrnmeh8LDWTpDT2smMd_tjxrLYbS_PsHZXJqclVS0JvenUGjtoGAaMjtAd0KLS44oGKuexESuRy9oQGbVVNDQksF_HZW0qWH2dXulrH1ZSgtpl7-oq6CPe8KSIjXQbfRgo0PqLVNtBpLPLy0k_U59fEaVdTuJUpyRGuQsTu9BvTfZqBG_zhw",
  ),
  (
    "RS512", "rsa", "", "eyJhbGciOiJSUzUxMiJ9.eyJzdWIiOiJtb29uYml0In0.CetHPiXzIlhHAPOiDBI3T5mPoIY4-qI8eL31SpVikc2DDEU9MdJ6fe_Tfa0LHkjl0Zz9Hm42UUYI3jkfTq2dq55bh9uiTANcXpzxfzPXNwQF7nY6QNphhX4zI0Gj4OcR6VPx0bCEVdAof6GP6iYCkyyhpnctWH_F9qcrYoO01UAaPWoxZReUZNnm061ovF6kogYdN4Xt-VrK2JisGOzaNQChPdMJCAVZQUaU8zsxLPh0-Di-aQm_xlAHrdS5TQ6aPmyVdN-dcFxM-nlEjeNqmCS7r5GfnmQq7fQBcy5kYcO8DPZ10KONGhl9p_w-X3MTBy0BMsoiUcyF16-MCdvCBw",
  ),
  (
    "PS256", "rsa", "", "eyJhbGciOiJQUzI1NiJ9.eyJzdWIiOiJtb29uYml0In0.Caqu04U9wb3mHee41xcSqaeAe0aWM2TGGTlBrnufFrMOkCl3m97_1EgzhzZpqOX5Layt5WBfAfzLoltjqUzoq4xUAA3qQdF8-vicoTNDMmMevbXi-HTvXDvbYj-1_ksQtuIsCTdH33M7H0tCrQhPlPBHGGF-np11S01jdeG-LXe3zNk0nJk7d2URVGOGyjHV5JMC0vK_9iBPMT1E4IxnVjoXHUFLvHSWv_XVx55uUtJwegAVXqXofzRanXVgJhhkVfAzNCWXTYLphmvQUdjzM9Arb_6hPYccdjKSwgU9GUGAOJT5nG3IuEC-92JzfE5zKhC8SW4_fuG0rcxaOl_tzQ",
  ),
  (
    "PS384", "rsa", "", "eyJhbGciOiJQUzM4NCJ9.eyJzdWIiOiJtb29uYml0In0.ZxB5l1yih2iU1odgMyP0KVtDXoGmpGqMXV1Py8guf9edwTR0DQzqhD-Jui61OCrA4W0jKJJGtPIn2Cg8w8PV2HpDghQpRO9Jkyz2AGGGxvfBJpreP1FdJ_gk9zjXMCad-8fbXPtusniOEtxQefirCMvME4rRJwt0ufFfuOidmEJqiThxwyEakPYMK7eVMvcZUjBcTSkIYwTDF1h6ZhCOxCL7dGyxQbfzMi6Yv7pJwmHgS2uDR4snX2YkcCsZAZac9ZoUeKtvQDWN1PnWiTlvUrS-ZiDcBeUfqf3hlJJ_D_IP0y-ErOmVo0oxfX6SfbDQ2wkBZxtxi3OAbdCEgJUlNQ",
  ),
  (
    "PS512", "rsa", "", "eyJhbGciOiJQUzUxMiJ9.eyJzdWIiOiJtb29uYml0In0.q64vEHq8zEB5VpfMtF5UcFHX8PuXtRrFUZ3QIWibUZBcpUob_tJ_d1uYl8pGhZbT8QdtFKt8qY0AngsdbXLO4n1dmftsTqBRTGBNLfTCSnECaIOaeV5BnpicrlRDQP2ozQwDeIg4U9Zd4fsvp5GbWgCgoAGAqNDlFdhWlnELA7_uErZIa7Le6TbdjHSCa7mmv3yijPi_vKc5vcUyCJxJKPhenCWgWnd-maga6cAcrLbI-iwpuYVUOSLFQoqTW320mDVWHdNEVTm6irY58GiISgnM3IS7Fkf9NlSIL1amVeWtF2Cg4eRm5CYffkUwJxMIdkV0Mfl8HHq5aHPg8JXPAw",
  ),
  (
    "ES256", "p256", "", "eyJhbGciOiJFUzI1NiJ9.eyJzdWIiOiJtb29uYml0In0.cDdxrGyB4lymNPh-rTsnPj1twDn9NEn76x5kVD0ZnrLkvO5btUphx5Mn3wQrS0vGTLurtU3xAdFgS7dEPiu6wA",
  ),
  (
    "ES384", "p384", "", "eyJhbGciOiJFUzM4NCJ9.eyJzdWIiOiJtb29uYml0In0.vIOs_78JzVT_67So3TjzA08rdNN2hh9_XXv42mEqrygoEp-aa_hpP4WUVVqyAEkmt53EC94mQf06Op6x62vlt4sENUyg6rZiz0s0x4axcFi-GoTAwHvFuGXn-W5YM45P",
  ),
  (
    "ES512", "p521", "", "eyJhbGciOiJFUzUxMiJ9.eyJzdWIiOiJtb29uYml0In0.AcS3rrqiph14XHUi-h7V_87WMEQK38RTarurlUKK6JZVouWAZsGj4NHSnww5nRuwR871VUNCEA1V5ihNqFA_W3YTAFjWVlwd9E-IM_fMcqxS9BEjhsiT1AcKtn4NrA2fjwYbR2u_n8o-eix4gFuuA2LGu1gw6seYtrHQ1AUZkeq-mIEp",
  ),
  (
    "EdDSA", "ed", "", "eyJhbGciOiJFZERTQSJ9.eyJzdWIiOiJtb29uYml0In0.usBuA4JpJm3qQHqouOzGIsciseDxL6hiDT70c_77q2MTdXMbU_tby4r9Wcifp5U-Rcm-1HUJWLPaBjuOcZqwDg",
  ),
  (
    "RSA-OAEP", "rsaEnc", "A256GCM", "eyJhbGciOiJSU0EtT0FFUCIsImVuYyI6IkEyNTZHQ00ifQ.6MAOdFgGwSTu2l4dN6Qft7Zx5y8PjEUxUsNQ0Fn098aartR-f65Ot6OVnHyGkYeM7FE7jk64GsbqSYCWFe2MOn74ZTkckDrzZ0cxXeMby6VAJ19_G1KZjcsMcPsWhfyEq77Y4JMuOEcIAKQfua2wuAf0oRTS_H8firQ2dctprYnMZpqOoAVTbL1PqU0gINQ39H74_2QWgpB4YdfQRRUnIFg12L9OM7IjQbLUxJF48lRGnOZ2PdUsYxSGaDSTZLWzVZCS-lqPblIHM6PTOzs5INqXjKNwefJhUAh2uemJ4QZ8DOeV94gXK2gJfsqKKDKOKQR0JMzoNIYH__XQB3TmDQ.2z8rPrGzNqralg0Y.-rg0pccLowG7Wn6qKYoXD9TRePKbV-EJ.DwQwlJI0ujwUT8uFZgn-fA",
  ),
  (
    "RSA-OAEP", "rsaEnc", "A128CBC-HS256", "eyJhbGciOiJSU0EtT0FFUCIsImVuYyI6IkExMjhDQkMtSFMyNTYifQ.FOPVeKtwfjUgfvZeKxKrSrvlOqCBelfJvZbgpuJq_CvuSj93M4itwj15oZD2fN3Id9P01c5Aj2PIjY81mrZpI_fAeQpsIkIVP4MoSfEzJoKbCSKm28WZ0j05Mf12p0pH2R13qIBF_3ZniWHsnvp6F6HA5zbmrkkxa4LJ3OZBv5-76o0VGhGIZFk_pu7cuNiEqIen-Wj77_nSzkAr0pCVug9iRzn-lnZKJKza2uI7eSyg9FhXVYaFr8OXZ_3RmPjyvzBTpY9Q0-A1DfFGI2rvIedft_yTFBBl04KFJNU_R66TzIWESl4bGpWL96wfTSdijlqWdTcFpiJXX6i82UWP9A.pBToS5YuE-ykollGRJjBIw.3vZf06GkCswZwvaB0XbfCfNK5P-PBvO0aNqaUzSEihA.9BiXSVygnOLe5gD4tsqI9w",
  ),
  (
    "RSA-OAEP-256", "rsaEnc", "A256GCM", "eyJhbGciOiJSU0EtT0FFUC0yNTYiLCJlbmMiOiJBMjU2R0NNIn0.sI-MsH-zVVRoQWlMkes_PmsKUuyPq52NXHJOFqcjw-gcCkYRyVWa5y6QZNju5ib1-HECXxCzrw_yMmVb9aY5yn8WIX0pJm4LvskGdSlh_myXwYmCtjm-pkUB7Mt612jtKe9-rLybj0RSRpgjzc3K5pZiH2HwCkHKjYnOnz9XKLqQZEJSIA3E79qsvoaqPQPI_sYRrB7qkYGp2OrCCdwNJ3S5O_4LVpa70y6Cu5pdnmD9Xy5P2PRp0-lzxegE5BEOPoLoGR4NEO37LJUzr1Z8RJg99gw1eAvH3ejlrellzomDQUPMuz7CsPRTvYUma_OZx1BdV0PHEI8fIrjr4qg85Q.R-2cKzQT9bRHXs39.2RQz4kTq3iT4uQ3055VOyQkmyObbMrkuTQy-mg.hZF1Ci6EndRCB_vYRVyzYg",
  ),
  (
    "RSA-OAEP-256", "rsaEnc", "A256CBC-HS512", "eyJhbGciOiJSU0EtT0FFUC0yNTYiLCJlbmMiOiJBMjU2Q0JDLUhTNTEyIn0.OhJoOJBJs0yH8h2YY_E7_bMPvRspkOw-mCiJsJaNz8jV56vnnmoxLhAnx8AqmwxWYLGGkE1w68ZhK-07PjHg8uEQJlq-JsuIx9s4X-2bTolq0uqG7U-Fv8iOQy-nftm8i3xKHFvhisa-i6AFZck7Q7HSim1BXSdM3aCOWO5QIsrsFrH06256maHETsuNMr3_Gt8erW_lpbDTsqFAKIXICknvLdPttFPaM_0aBGqCZNRHApDdfXkisrx9XOvJP3YIrpZZYq9GVvozuxCMpbUTYF3ro1QXk-nl_48CJR7fgpAbA_Rak3gWCyi6RccgTYYEdty3AJ0VDCgfc6sBLg-PWA.R-QgJAC8WkbVcl8-RfnfXA.Pf7fd4R6dxkHsYqbDeQwzSeGCfCc2ihvFdpptS3KXZ78_ByXapEeszXxpglB6Ii_.gjxaqEt2HmcM9qDPtQGeMJfXwsYV14zrIyH-AazQzcw",
  ),
  (
    "ECDH-ES", "ecdh256", "A128GCM", "eyJhbGciOiJFQ0RILUVTIiwiZW5jIjoiQTEyOEdDTSIsImVwayI6eyJrdHkiOiJFQyIsImNydiI6IlAtMjU2IiwieCI6IjhDbGVTZUlHZGVTcktDRC1GWm04NDhxbVZGMnBFRndWbFo2eUwtWkZxbjgiLCJ5IjoiTXlzaUlHR1lzSTd6d3lZR1hoRnk0RkhOYklXeWZHMFpwT0xMcmxRdlBJQSJ9fQ..twQ_fSYwwbezw-Gb.xpsGWf97JJCXPbHqYbhOhG2pjp8WZ3k.al2glHBXS1Lkpm3tCmnupA",
  ),
  (
    "ECDH-ES", "ecdh384", "A256GCM", "eyJhbGciOiJFQ0RILUVTIiwiZW5jIjoiQTI1NkdDTSIsImVwayI6eyJrdHkiOiJFQyIsImNydiI6IlAtMzg0IiwieCI6Inpsd2lyY0tLMlg3Yk52bVc2akYwYTNBejdUNGxzMFYyU1pvcTU5M3BwODRZaVplcVI4eGdVNG13T3FZY0tMckkiLCJ5IjoiWFZ1WHF4SjBWbHMxcnhaa3JBVEZDV0Z4RDAwTm1ZOWs2eXZUOWowQU12eG0wYTRhOW9mLTA0WGRqRUZJOUxTSCJ9fQ..F0PoP9s_Kz6xszaq.UyGOvFBmczJWnT6iIj_GZyj3TGBccbA.6_7qRwsOuUkej7LIfmZdPQ",
  ),
  (
    "ECDH-ES", "ecdh521", "A128CBC-HS256", "eyJhbGciOiJFQ0RILUVTIiwiZW5jIjoiQTEyOENCQy1IUzI1NiIsImVwayI6eyJrdHkiOiJFQyIsImNydiI6IlAtNTIxIiwieCI6IkFFWHBLbEhnNmVnN2NHb2hwQkRyb25HQ2Z5Q08wQTliRElqeElBcHJfa093Zms3cUlmZ1ZPRmYxVndtZmRUU19zSnRJUjVuT2RqZDJqakU5OGxYWFBOajgiLCJ5IjoiQUg0UWdTYWRpOVVQS1BYbW9pTEVXc0RHN1Z5S2RWYWtudmprVmpXYy1YUmwzREdJamJpT1pCaXhtdUFqanl0T09KVDF6cV9LckRrdTZ4LTNmVk5id2UtdyJ9fQ..wSONQ9DbpXVHv9v6uIY3sQ.hu0z2ateNySf7kbHBF7WaomXa8wiNs_A3ZM52_EL_dI.LMibECVWD_Rvtrimdxdvig",
  ),
  (
    "ECDH-ES", "x25519", "A256CBC-HS512", "eyJhbGciOiJFQ0RILUVTIiwiZW5jIjoiQTI1NkNCQy1IUzUxMiIsImVwayI6eyJrdHkiOiJPS1AiLCJjcnYiOiJYMjU1MTkiLCJ4IjoiWklaRy1OTFp5Q3BDUW1CcE02VHFxZE56UE1vZkxFQnlEZy1TeU00SnhCdyJ9fQ..bp3-m1dITiTve7JsbropTA.d6CNOimS-JaosxbIF3tPLwPQHL3yao76w6tLl3QxjuI.7vcD9CBMsoXgY2dDFlgMWh6JR-qLV9MBMRQ6G7NBDx8",
  ),
  (
    "ECDH-ES+A128KW", "ecdh256", "A256GCM", "eyJhbGciOiJFQ0RILUVTK0ExMjhLVyIsImVuYyI6IkEyNTZHQ00iLCJlcGsiOnsia3R5IjoiRUMiLCJjcnYiOiJQLTI1NiIsIngiOiIxSTBNeFE4VTFGaFhlbHhOOHhSQWVERDk3Z1puaHFETE9rUWRKbmQtQ3RNIiwieSI6ImN4Z1FzWmFhTWRuRXhFZGpsOU9JU19SRERyaU5CdFlPQXZaX2prWnJLYmsifX0._3PvzB1bDYagjZzLXXETt2t79bsa-4LsAZVve5m2f0keLv05olqEGA.RJjBI41D0NuldUe_.s5Q5sTT3wYPpayoPExr-ptYRhXa6OpZNjY3EW3rj.iL4m27nwBfwqghWeOcR0HQ",
  ),
  (
    "ECDH-ES+A128KW", "x25519", "A128GCM", "eyJhbGciOiJFQ0RILUVTK0ExMjhLVyIsImVuYyI6IkExMjhHQ00iLCJlcGsiOnsia3R5IjoiT0tQIiwiY3J2IjoiWDI1NTE5IiwieCI6IlpJWkctTkxaeUNwQ1FtQnBNNlRxcWROelBNb2ZMRUJ5RGctU3lNNEp4QncifX0.h0EzGT4PRabfpujsggES7hXH758Bkqo4.Whc_4qQU6EuWLhPs.-uP18T8YKvJhVaNpafysA2x-bwbzYWRwIhqUfzW5.OXaN4BUPOJ4nTl9wdxDyvg",
  ),
  (
    "ECDH-ES+A256KW", "ecdh521", "A256GCM", "eyJhbGciOiJFQ0RILUVTK0EyNTZLVyIsImVuYyI6IkEyNTZHQ00iLCJlcGsiOnsia3R5IjoiRUMiLCJjcnYiOiJQLTUyMSIsIngiOiJBRVhwS2xIZzZlZzdjR29ocEJEcm9uR0NmeUNPMEE5YkRJanhJQXByX2tPd2ZrN3FJZmdWT0ZmMVZ3bWZkVFNfc0p0SVI1bk9kamQyampFOThsWFhQTmo4IiwieSI6IkFINFFnU2FkaTlVUEtQWG1vaUxFV3NERzdWeUtkVmFrbnZqa1ZqV2MtWFJsM0RHSWpiaU9aQml4bXVBamp5dE9PSlQxenFfS3JEa3U2eC0zZlZOYndlLXcifX0.aewyCrARhiQMgXCIjde-ur06LJyHArZ0vVreyVV8dTyEj_XMDKXKnQ.CrUxwh2PaTjPJOsg.Y5Yz8yXaR_Pj6C-CrK9XerJRVPozstoIXZeApQf-.EK6oS232rbhyuFbpTwVXDQ",
  ),
  (
    "ECDH-ES+A256KW", "x25519", "A128CBC-HS256", "eyJhbGciOiJFQ0RILUVTK0EyNTZLVyIsImVuYyI6IkExMjhDQkMtSFMyNTYiLCJlcGsiOnsia3R5IjoiT0tQIiwiY3J2IjoiWDI1NTE5IiwieCI6Im5NNkVJY2NiVmotbzFHdHV2TFNrei1qZzlGcDNSdE9XdnM3WUM1dWJBVkEifX0.GijiSKHIRlJw2fjZYSLlP6scsEpjM_zht4Os8-1I_cniSwZcJL383Q.zZWQigdBWbdpZfS_x0wCxQ.H1b1RhD8PXHqFSthDZHCIjSzm3SZohcAw3b0g3okoYrgkquaYnEFpFAodUxhbR3i.aRzihUtYLXgKba2IF8sijQ",
  ),
]
