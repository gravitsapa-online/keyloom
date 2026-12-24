use crate::model::MODELS;

// Apple's Ukrainian layout and Ukrainian-PC swap the S and B keys.
const MAP: [&str; 4] = [
    "qwertyuiop[]asdfghjkl;'zxcvbnm,.",
    "йцукенгшщзхъфывапролджэячсмитьбю",
    "йцукенгшщзхїфивапролджєячсмітьбю",
    "йцукенгшщзхїфівапролджєячсмитьбю",
];
const COMMANDS: &str =
    "cd ls rm cp mv ln du df ps sh vi go cc wc tr fd rg ad at bg fg id ip nc dd \
    git npm npx pip uv apt ssh scp cat sed awk pwd env man dir tar zip vim top zsh yum dnf \
    node bash sudo brew curl grep make tail head echo test exit docker cargo rustc python kubectl";

fn remap(word: &str, from: usize, to: usize) -> Option<String> {
    word.chars()
        .map(|c| {
            let key = MAP[from].chars().position(|k| k == c)?;
            MAP[to].chars().nth(key).filter(|c| c.is_alphabetic())
        })
        .collect()
}

// Pick a layout for shared spellings without retaining anything between fields.
fn cyrillic_preference(context: &str) -> Option<usize> {
    for token in context.split_whitespace().rev().take(3) {
        let w = token
            .trim_matches(|c: char| !c.is_alphabetic())
            .to_lowercase();
        let diff = MODELS[1].frequency(&w) - MODELS[2].frequency(&w);
        if diff.abs() > 0.6 {
            return Some(if diff > 0.0 { 1 } else { 2 });
        }
    }
    None
}

fn choose(word: &str, context: &str) -> Option<(String, usize)> {
    let len = word.chars().count();
    let latin = word.is_ascii();
    if !(1..=36).contains(&len)
        || word.chars().skip(1).any(char::is_uppercase)
        || !word.chars().any(char::is_alphabetic)
        || word.contains(['/', '@', ':', '_', '-', '\\'])
    {
        return None;
    }
    let lower = word.to_lowercase();
    if (len == 1 && lower != "z")
        || (latin
            && lower.split_once('.').is_some_and(|(_, ext)| {
                matches!(
                    ext,
                    "com" | "org" | "net" | "dev" | "io" | "ru" | "ua" | "app" | "rs" | "js" | "py"
                )
            }))
    {
        return None;
    }
    let sources = if latin { 0..1 } else { 1..3 };
    let mut frequency = 0.0_f32;
    let mut cost = f32::INFINITY;
    for src in sources.clone() {
        frequency = frequency.max(MODELS[src].frequency(&lower));
        cost = cost.min(MODELS[src].cost(&lower));
    }
    if (len >= 3 && frequency >= 2.4) || (len == 2 && frequency >= 3.6) {
        return None;
    }

    let mut choices = Vec::new();
    let layouts = if latin { 0..1 } else { 1..4 };
    for src in layouts {
        for dst in 0..MAP.len() {
            let lang = dst.min(2);
            if src.min(2) == lang {
                continue;
            }
            let Some(candidate) = remap(&lower, src, dst) else {
                continue;
            };
            // Only fall back to PC when the native mapping has no viable match.
            if candidate == lower || choices.iter().any(|(_, l, _)| *l == lang) {
                continue;
            }
            let model = &MODELS[lang];
            let freq = model.frequency(&candidate);
            let candidate_cost = model.cost(&candidate);
            let gain = cost - candidate_cost;
            let accept = match len {
                1 => candidate == "я",
                2 => freq >= 5.5 && freq - frequency >= 2.0,
                3 => freq >= 3.8 && freq - frequency >= 1.8,
                _ if freq > 0.0 => {
                    freq - frequency >= 1.0
                        && (freq >= 3.5 || gain > 0.4 || (!latin && lang != 0 && freq >= 2.8))
                }
                // Require a large language-model margin for unseen words.
                _ => {
                    len >= 6
                        && frequency == 0.0
                        && candidate_cost < 1.35
                        && gain > 1.0
                        && word.chars().all(char::is_alphabetic)
                }
            };
            if accept {
                choices.push((candidate, lang, freq - 0.35 * candidate_cost));
            }
        }
    }
    choices.sort_by(|a, b| b.2.total_cmp(&a.2));
    let (mut text, mut lang, score) = choices.first()?.clone();
    if let Some((other, other_lang, next)) = choices.get(1) {
        if other == &text && latin && score - next < 0.75 {
            lang = cyrillic_preference(context).unwrap_or(1);
        } else if other != &text && latin && lang != *other_lang && score - next < 1.0 {
            match cyrillic_preference(context).or_else(|| (score - next < 0.45).then_some(1)) {
                Some(preferred) if preferred == *other_lang => {
                    text.clone_from(other);
                    lang = preferred;
                }
                _ => {}
            }
        } else if other != &text && score - next < 0.45 {
            return None;
        }
    }
    if word.starts_with(char::is_uppercase) {
        let mut chars = text.chars();
        text = chars.next()?.to_uppercase().collect::<String>() + chars.as_str();
    }
    Some((text, lang))
}

fn layout_hint(token: &str) -> Option<usize> {
    let lower = token
        .trim_end_matches(['!', '?', '.', ',', ':', ';'])
        .to_lowercase();
    let word = lower.as_str();
    // Some words use identical keys in both layouts. Only switch the layout;
    // callers must not retype text that is already correct.
    if word.chars().count() >= 2 && word.chars().all(|c| ('а'..='я').contains(&c)) {
        let ru = MODELS[1].frequency(word);
        let uk = MODELS[2].frequency(word);
        if uk >= 4.0 && uk - ru >= 1.6 && remap(word, 1, 2).as_deref() == Some(word) {
            return Some(2);
        }
        if ru >= 4.0 && ru - uk >= 1.6 && remap(word, 2, 1).as_deref() == Some(word) {
            return Some(1);
        }
    }
    None
}

// An empty replacement means only the keyboard layout needs to change.
pub fn suggest(sample: &str, terminal: bool) -> Option<(String, usize)> {
    let line = sample.strip_suffix(' ')?;
    let (context, token) = line.rsplit_once(char::is_whitespace).unwrap_or(("", line));
    let word = token.trim_end_matches(['!', '?', '.', ',', ':', ';']);
    if terminal
        && (word.chars().count() < 3
            || COMMANDS
                .split_whitespace()
                .any(|cmd| cmd.eq_ignore_ascii_case(word)))
    {
        return None;
    }
    if let Some(lang) = layout_hint(token) {
        return Some((String::new(), lang));
    }
    if word != token {
        if let Some((mut text, lang)) = choose(word, context) {
            if let Some((whole, other)) = choose(token, context) {
                if MODELS[other].frequency(&whole.to_lowercase()) >= 3.5 {
                    return Some((whole, other));
                }
            }
            text.push_str(&token[word.len()..]);
            return Some((text, lang));
        }
        if MODELS
            .iter()
            .any(|m| m.frequency(&word.to_lowercase()) >= 2.4)
        {
            return None;
        }
    }
    choose(token, context)
}

#[test]
fn mac_ukrainian_in_terminal() {
    for (input, expected) in [
        ("прывит", "привіт"),
        ("сьогодни", "сьогодні"),
        ("кыъв", "київ"),
        ("справы", "справи"),
        ("працюэ", "працює"),
        ("ghsdbn", "привіт"),
    ] {
        assert_eq!(
            suggest(&format!("~ % {input} "), true),
            Some((expected.into(), 2)),
            "{input}"
        );
    }
    assert_eq!(layout_hint("дякую"), Some(2));
    assert_eq!(layout_hint("Як"), Some(2));
    assert_eq!(layout_hint("день"), None);
}

#[test]
fn examples() {
    for (s, out, i) in [
        ("ghbdtn", "привет", 1),
        ("Ghbdsn", "Привіт", 2),
        ("руддщ", "hello", 0),
        ("іщщки", "boors", 0),
        ("іщщли", "books", 0),
        ("привыт", "привіт", 2),
        ("сьогодны", "сьогодні", 2),
        ("crf;b", "скажи", 1),
        ("rfr", "как", 1),
        ("ltkf", "дела", 1),
        ("hf,jnf", "работа", 1),
        ("cgfcb,j", "спасибо", 1),
        ("ghjdthrf", "проверка", 1),
        ("gjujlf", "погода", 1),
        ("сьогодні gjujlf", "погода", 2),
        ("z", "я", 1),
        ("ns", "ты", 1),
        ("pfdnhf", "завтра", 1),
        ("ghbdtn,", "привет,", 1),
        ("цщкдв", "world", 0),
        ("lzre.", "дякую", 2),
        ("xnj", "что", 1),
        ("ltkf.", "делаю", 1),
        ("yjxm.", "ночью", 1),
        ("oj,", "щоб", 2),
        ("ghbdtn!", "привет!", 1),
    ] {
        assert_eq!(
            suggest(&format!("{s} "), false),
            Some((out.into(), i)),
            "{s}"
        );
    }
}

#[test]
fn unseen_inflections_use_trigrams() {
    let word = "перепрограммировавшийся";
    assert_eq!(MODELS[1].frequency(word), 0.0);
    let input = remap(word, 1, 0).unwrap();
    assert_eq!(suggest(&format!("{input} "), false), Some((word.into(), 1)));
}

#[test]
fn protect() {
    for s in [
        "hello",
        "API",
        "abc123",
        "git_commit",
        "userName",
        "https://ghbdtn",
        "ghbdtn.com",
        "завтра",
        "a@b.me",
        "ghb",
        "привет",
        "привіт",
        "hello,",
        "world",
        "a",
        "I",
        "yes",
        "работа",
        "is",
        "it",
        "we",
        "or",
        "to",
        "in",
        "the",
        "app.js",
        "git",
        "npm",
        "ssh",
        "--help",
        "~/.config",
        "foo.bar",
        "test",
        "",
    ] {
        assert_eq!(suggest(&format!("{s} "), false), None, "{s}");
    }
    assert_eq!(suggest("как ", false), Some((String::new(), 1)));
    assert_eq!(suggest("дякую ", false), Some((String::new(), 2)));
    for cmd in COMMANDS.split_whitespace().chain(["z", "ns"]) {
        assert_eq!(suggest(&format!("~ % {cmd} "), true), None, "{cmd}");
    }
}
