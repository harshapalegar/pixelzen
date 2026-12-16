import AVFoundation
import Foundation
import Testing

@testable import PixelZen

/// What Zen's voice is given to say: written forms it read wrongly, as they're said.
@Suite struct SpokenFormsTests {
	@Test(arguments: [
		// Rupees: "₹4,200" was said as "four, two hundred".
		("Fares start at ₹4,200.", "Fares start at 4,200 rupees."),
		("₹1 each, Rs. 500 in all", "1 rupee each, 500 rupees in all"),
		("INR 2,500 or ₹2.5k", "2,500 rupees or 2.5 thousand rupees"),
		("It's ₹1.5 Cr, down from ₹2 crore.", "It's 1.5 crore rupees, down from 2 crore rupees."),
		("About ₹12L", "About 12 lakh rupees"),
		("₹500/night", "500 rupees per night"),
		("₹12,34,567", "12 lakh 34,567 rupees"),
		("1,50,000 people", "1 lakh 50,000 people"),
		("2,00,00,000", "2 crore"),
		("1,00,005", "1 lakh 5"),
		("1,234,567 people", "1,234,567 people"),
		// Ranges.
		("5–10 people", "5 to 10 people"),
		("9 AM–5 PM", "9 AM to 5 PM"),
		("10–15%", "10 to 15%"),
		("Open Mon–Fri", "Open Mon to Fri"),
		("₹1,800–₹5,100", "1,800 rupees to 5,100 rupees"),
		("$20-30 a night", "$20 to 30 a night"),
		("$20 - $5 = $15", "$20 - $5 = $15"),
		("Flight 123 – 4,200", "Flight 123 – 4,200"),
		("2026-12-04", "2026-12-04"),
		("cost–benefit", "cost–benefit"),
		// Signs.
		("~20 minutes", "about 20 minutes"),
		("It costs ~₹4,200", "It costs about 4,200 rupees"),
		("≈ 3.5 hours", "about 3.5 hours"),
		("−5°C outside", "-5°C outside"),
		("-5°C outside", "-5°C outside"),
		("±2 points", "plus or minus 2 points"),
		("5 * 3 = 15", "5 × 3 = 15"),
		("It's 5 × 3 metres", "It's 5 times 3 metres"),
		("2× faster", "2 times faster"),
		("AT&T and Q&A", "AT and T and Q and A"),
		("BLR → DEL", "BLR to DEL"),
		("BLR -> DEL", "BLR to DEL"),
		("You're #1", "You're number 1"),
		("It's in C#.", "It's in C sharp."),
		("No. 5 on the list", "number 5 on the list"),
		("approx. 20", "about 20"),
		// Rates and times.
		("90 km/h", "90 kilometers per hour"),
		("$20/month", "$20 per month"),
		("$9.99/mo", "$9.99 per month"),
		("day/night cycle", "day/night cycle"),
		("The drive is 2h 45m.", "The drive is 2 hours 45 minutes."),
		("1h 1m", "1 hour 1 minute"),
		("2 hrs or 30 mins", "2 hours or 30 minutes"),
		("2 hours", "2 hours"),
		("a 45m pool", "a 45m pool"),
		("Open 24/7", "Open 24 7"),
		("rated 4.5/5", "rated 4.5 out of 5"),
		("on 9/10", "on 9/10"),
		("$4K or €4.5k", "$4,000 or €4,500"),
		("$1,250K", "$1,250,000"),
		("$0.5K", "$500"),
		("4K video", "4K video"),
		("$2B", "$2 billion"),
		("1.5M views", "1.5 million views"),
		("seat 12B", "seat 12B"),
		// Links and files.
		("See https://www.youtube.com/watch?v=abc_d.", "See youtube.com."),
		("It's at https://x.com, then", "It's at x.com, then"),
		("(https://example.org/a/b)", "(example.org)"),
		("It's in ~/Downloads/report.pdf.", "It's in report.pdf."),
		("my_file.txt", "my file.txt"),
		// Emoji: the macOS voice reads them out.
		("Done ✅", "Done"),
		("👍", ""),
		("It's ☀️ and 20°", "It's and 20°"),
		("Press 1 or #2", "Press 1 or number 2"),
	])
	func writtenFormsAsTheyAreSaid(written: String, said: String) {
		#expect(SpeechText.spoken(text: written) == said)
	}

	@Test(arguments: [
		("-5 degrees today", "-5 degrees today"),
		("- milk\n* eggs\n• bread", "milk eggs bread"),
		("## Flights\n> quoted", "Flights quoted"),
		("**Bold** and *it*, _so_ too", "Bold and it, so too"),
		("snake_case", "snake_case"),
		("---\ndone\n---", "done"),
		("`code` and [a link](https://x.com)", "code and a link"),
		("5 * 3 and 2*2, **5** * 3", "5 × 3 and 2 × 2, 5 3"),
		("5* hotel", "5 hotel"),
		("C# is fine", "C# is fine"),
	])
	func markdownGoesAndTheRestStays(text: String, cleaned: String) {
		#expect(SpeechText.cleaned(text: text) == cleaned)
	}

	@Test func linesAreSaidApart() {
		#expect(
			SpeechText.spoken(text: "Three things:\n- milk\n- eggs\n\nThat's it.")
				== "Three things: milk. eggs. That's it.")
	}

	/// What's written is never lost: a reply of plain words comes through untouched.
	@Test(arguments: [
		"Done, Chrome's open on your Gmail inbox.", "It's 3:30 PM on Friday, 4 December.",
		"The total is $1,200.50 (up 5%).",
		"Call +91 98765 43210, or mail me@x.com.", "He said \"no\" — twice.", "Version 1.0.17 is out; M4 Macs too.",
		"Ça va? Très bien, merci.", "आपका दिन शुभ हो।", "Either/or, and/or, A/B.",
	])
	func plainWordsAreLeftAlone(text: String) {
		#expect(SpeechText.spoken(text: text) == text)
	}
}
