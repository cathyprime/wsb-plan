use std::io::Read;

use anyhow::Context;

#[derive(Debug, Clone)]
pub struct Lesson {
    pub date: String,
    pub start: String,
    pub stop: String,
    pub room: String,
    pub subject: String,
    pub form: String,
    pub subform: String,
    pub group: String,
    pub instructor: String,
    pub link: Option<String>,
}

#[derive(Debug)]
pub struct Day {
    pub date: String,
    pub lessons: Vec<Lesson>,
}

/// Parse the schedule CSV into days, each holding its lessons sorted by start time.
///
/// Accepts anything `Read`: `&bytes[..]` for an in-memory conversion, or a `File`
/// from disk. `csv::Reader` buffers internally, so no `BufReader` is needed.
pub fn parse_schedule<R: Read>(rdr: R) -> anyhow::Result<Vec<Day>> {
    let mut reader = csv::Reader::from_reader(rdr);

    let headers = reader.headers().context("reading CSV header")?.clone();
    let col = |name: &str| -> anyhow::Result<usize> {
        headers
            .iter()
            .position(|h| h == name)
            .with_context(|| format!("missing column: {name}"))
    };

    let c_date = col("Data")?;
    let c_start = col("Godzina rozpoczęcia")?;
    let c_stop = col("Godzina zakończenia")?;
    let c_room = col("Sale")?;
    let c_subject = col("Przedmiot")?;
    let c_form = col("Forma zajęć")?;
    let c_subform = col("Podforma zajęć")?;
    let c_group = col("Nazwy grup")?;
    let c_first = col("Imię")?;
    let c_last = col("Nazwisko")?;
    let c_link = col("Link do spotkania online")?;

    let mut lessons: Vec<Lesson> = Vec::new();
    for (i, rec) in reader.records().enumerate() {
        let rec = rec.with_context(|| format!("reading CSV row {}", i + 2))?;
        let field = |idx: usize| rec.get(idx).unwrap_or("").trim().to_string();

        let link = field(c_link);
        lessons.push(Lesson {
            date: field(c_date),
            start: field(c_start),
            stop: field(c_stop),
            room: field(c_room),
            subject: field(c_subject),
            form: field(c_form),
            subform: field(c_subform),
            group: field(c_group),
            instructor: format!("{} {}", field(c_first), field(c_last))
                .trim()
                .to_string(),
            link: if link.is_empty() { None } else { Some(link) },
        });
    }

    // ISO dates ("YYYY-MM-DD") and zero-padded times ("HH:MM") sort lexicographically
    // == chronologically, so no date parsing needed for ordering.
    lessons.sort_by(|a, b| a.date.cmp(&b.date).then_with(|| a.start.cmp(&b.start)));

    let mut days: Vec<Day> = Vec::new();
    for lesson in lessons {
        match days.last_mut() {
            Some(day) if day.date == lesson.date => day.lessons.push(lesson),
            _ => days.push(Day {
                date: lesson.date.clone(),
                lessons: vec![lesson],
            }),
        }
    }

    Ok(days)
}

#[cfg(test)]
mod tests {
    use super::*;

    const SAMPLE: &str = "\
Data,Godzina rozpoczęcia,Godzina zakończenia,Sale,Przedmiot,Forma zajęć,Podforma zajęć,Nazwy grup,Imię,Nazwisko,Link do spotkania online
2026-09-26,11:20,14:25,B202,Zarządzanie,ćwiczenia,terenowy,grupa,Maciej,Lubas,
2026-09-20,14:50,17:55,\"B201 lab (+), B205 VR\",Gry VR,laboratorium,standard,grupa,Marcin,Kopeć,
2026-09-20,08:00,11:05,,Projekt,seminarium,zdalny,grupa,Marcin,Kopeć,https://example.com/x
";

    #[test]
    fn groups_sorts_and_handles_optionals() {
        let days = parse_schedule(SAMPLE.as_bytes()).unwrap();

        // two distinct dates -> two days, earliest first
        assert_eq!(days.len(), 2);
        assert_eq!(days[0].date, "2026-09-20");
        assert_eq!(days[1].date, "2026-09-26");

        // within the day, lessons sorted by start time
        let d0 = &days[0];
        assert_eq!(d0.lessons.len(), 2);
        assert_eq!(d0.lessons[0].start, "08:00");
        assert_eq!(d0.lessons[1].start, "14:50");

        // quoted field with embedded comma preserved
        assert_eq!(d0.lessons[1].room, "B201 lab (+), B205 VR");

        // empty room -> empty string; empty link -> None; present link -> Some
        assert_eq!(d0.lessons[0].room, "");
        assert_eq!(d0.lessons[0].link.as_deref(), Some("https://example.com/x"));
        assert_eq!(d0.lessons[1].link, None);

        // instructor joined
        assert_eq!(d0.lessons[0].instructor, "Marcin Kopeć");
    }
}
