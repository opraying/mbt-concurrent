/// - **Overlay**: constructor-arg — Effect-v4 `IdGenerator` for tool-call and response identifiers.

///|
let default_id_alphabet : String = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"

///|
let default_id_separator : String = "_"

///|
let default_id_size : Int32 = 16

///|
/// Configuration for a custom ID generator (Effect `IdGenerator.MakeOptions`).
#derive(Eq, @debug.Debug)
pub(all) struct IdGeneratorOptions {
  alphabet : String
  prefix : String?
  separator : String
  size : Int32
}

///|
/// Builds generator options, defaulting to the Effect alphabet, `"_"` separator
/// and size 16.
pub fn IdGeneratorOptions::make(
  alphabet~ : String = default_id_alphabet,
  prefix? : String,
  separator~ : String = default_id_separator,
  size~ : Int32 = default_id_size,
) -> IdGeneratorOptions {
  { alphabet, prefix, separator, size, }
}

///|
/// Service that produces identifiers for AI features (Effect `IdGenerator`).
pub(all) struct IdGenerator {
  alphabet : String
  prefix : String?
  separator : String
  size : Int32
  random : @Concurrent.Random
}

///|
fn IdGenerator::generate_with(self : IdGenerator) -> String {
  let chars = StringBuilder()
  let len = self.alphabet.length()
  let mut i = 0
  while i < self.size {
    let index = (self.random.next_double() * len.to_double()).to_int()
    let clamped = if index >= len {
      len - 1
    } else if index < 0 {
      0
    } else {
      index
    }
    chars.write_char(self.alphabet.get_char(clamped).unwrap())
    i = i + 1
  }
  let identifier = chars.to_string()
  match self.prefix {
    None => identifier
    Some(prefix) => "\{prefix}\{self.separator}\{identifier}"
  }
}

///|
/// Generate the next identifier (Effect `IdGenerator.generateId`).
#alias(generateId)
pub fn IdGenerator::generate_id(self : IdGenerator) -> String {
  self.generate_with()
}

///|
/// The default generator, producing IDs like `id_XXXXXXXXXXXXXXXX`
/// (Effect `IdGenerator.defaultIdGenerator`).
pub fn default_id_generator(
  random~ : @Concurrent.Random = @Concurrent.Random::make(),
) -> IdGenerator {
  {
    alphabet: default_id_alphabet,
    prefix: Some("id"),
    separator: default_id_separator,
    size: default_id_size,
    random,
  }
}

///|
/// Create a custom generator, failing when the separator is part of the
/// alphabet (Effect `IdGenerator.make`).
pub fn IdGenerator::make(
  options : IdGeneratorOptions,
  random~ : @Concurrent.Random = @Concurrent.Random::make(),
) -> IdGenerator raise AiIllegalArgumentError {
  if options.alphabet.contains(options.separator) {
    raise ai_illegal(
      "The separator \"\{options.separator}\" must not be part of the alphabet \"\{options.alphabet}\".",
    )
  }
  {
    alphabet: options.alphabet,
    prefix: options.prefix,
    separator: options.separator,
    size: options.size,
    random,
  }
}

///|
/// Layer-style constructor that provides a generator from options
/// (Effect `IdGenerator.layer`).
pub fn IdGenerator::layer(
  options : IdGeneratorOptions,
  random~ : @Concurrent.Random = @Concurrent.Random::make(),
) -> IdGenerator raise AiIllegalArgumentError {
  IdGenerator::make(options, random~)
}
