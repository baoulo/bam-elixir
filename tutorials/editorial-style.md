# Editorial style

These drafts are technical essays. Write in complete sentences. Name the module and the function when a behaviour matters. Prefer a concrete byte, flag, or file over a general claim.

Stay curious about why the format is shaped the way it is, and say when the answer is a historical limit such as the 16-bit bin or the 64 KiB BGZF block. Be mildly skeptical of round numbers and of tools that agree with each other for the wrong reason. If samtools and this library disagree, the specification wins, and the disagreement is a bug to record.

Do not invent a first-person lab story. Do not invent benchmark numbers. Do not describe a draft as reviewed. `reviewed: false` stays until a person who knows the format says otherwise.

Synthetic examples only. No patient, donor, or clinical sequence. Diagrams are mermaid source in `tutorials/assets/`. Checked code fences start with `# check` and are run by `mix bam.tutorials`.

Front matter on every article: title, abstract, stage, status, date, keywords, prerequisites, reading time, library version, and `reviewed`.
