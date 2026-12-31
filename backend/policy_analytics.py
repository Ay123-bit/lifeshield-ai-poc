"""Small, explainable policy-clause analytics for the LifeShield PoC.

The classifier is trained on synthetic examples bundled with the source. It
does not train on uploaded customer policies and is not an underwriting tool.
"""

from collections import Counter, defaultdict
import math
import re


TRAINING_EXAMPLES = {
    "coverage": [
        "The policy provides life cover for the insured during the policy term.",
        "The sum assured is payable to the nominee on an eligible death claim.",
        "This rider adds accidental death benefit to the base coverage.",
        "The benefit amount is based on the selected cover option.",
        "The contract covers the life assured for the chosen duration.",
        "A terminal illness benefit may be included in the selected plan.",
        "The insurer pays the death benefit according to the policy schedule.",
        "Coverage starts after the policy is issued and the first premium is received.",
    ],
    "premium": [
        "The annual premium is payable every year on the due date.",
        "Premium payments can be monthly quarterly half yearly or yearly.",
        "A grace period is available for late premium payment.",
        "The policy may lapse if the premium remains unpaid after the grace period.",
        "The premium amount depends on age health and selected cover.",
        "The policyholder can choose the premium payment frequency.",
        "Tax and charges may be included in the premium illustration.",
        "A receipt is issued after the premium payment is processed.",
    ],
    "claims": [
        "The nominee should notify the insurer to start a claim.",
        "Submit the claim form death certificate and identity proof.",
        "The insurer reviews claim documents before settlement.",
        "Claim proceeds are paid to the registered nominee after approval.",
        "Contact the claims team for help with a claim submission.",
        "The claimant may need to provide hospital records and bank details.",
        "The insurer will communicate a decision after claim assessment.",
        "A claim can be submitted through the insurer service centre.",
    ],
    "exclusions": [
        "The policy excludes losses caused by fraud or material misrepresentation.",
        "Certain activities and circumstances are listed as exclusions.",
        "The insurer may reject a claim that falls under an exclusion.",
        "Read the contract for the complete list of exclusions.",
        "Intentional concealment of information can affect claim admissibility.",
        "An exclusion limits the circumstances in which a benefit is payable.",
        "The policy does not cover events specifically excluded in the contract.",
        "Review all exclusions before relying on a policy benefit.",
    ],
    "waiting_period": [
        "A waiting period applies from the policy commencement date.",
        "Death by suicide has a waiting period of ninety days.",
        "Some benefits become available only after the waiting period ends.",
        "The waiting period may restart after a policy revival.",
        "Check the contract for the applicable waiting period.",
        "A benefit is not payable during the stated waiting period.",
        "The initial waiting period begins when the policy starts.",
        "Waiting period terms vary by benefit and policy option.",
    ],
    "eligibility": [
        "Applicants must meet the minimum entry age requirement.",
        "The maximum age at policy maturity is stated in the schedule.",
        "Medical underwriting may be required before policy approval.",
        "Eligibility depends on age health and the information provided.",
        "The proposer must complete the application and health declaration.",
        "The insurer can request medical reports during underwriting.",
        "A policy is issued after the application is accepted.",
        "Check the entry age and residency conditions for eligibility.",
    ],
}

CATEGORY_LABELS = {
    "coverage": "Coverage and benefits",
    "premium": "Premium and payments",
    "claims": "Claims process",
    "exclusions": "Exclusions",
    "waiting_period": "Waiting periods",
    "eligibility": "Eligibility and underwriting",
    "other": "Other / review",
}


def _tokens(text: str) -> list[str]:
    return re.findall(r"[a-z]+|\d+", text.lower())


def _split_clauses(policy_text: str) -> list[str]:
    clauses = []
    for part in re.split(r"(?<=[.!?])\s+|\n+|\s+[•▪]", policy_text):
        cleaned = re.sub(r"\s+", " ", part).strip(" -•▪\t")
        if len(cleaned) >= 24:
            clauses.append(cleaned[:900])
    return clauses[:120]


def _train():
    label_counts = Counter()
    word_counts = defaultdict(Counter)
    vocabulary = set()
    for label, examples in TRAINING_EXAMPLES.items():
        for example in examples:
            words = _tokens(example)
            label_counts[label] += 1
            word_counts[label].update(words)
            vocabulary.update(words)
    return label_counts, word_counts, vocabulary


_LABEL_COUNTS, _WORD_COUNTS, _VOCABULARY = _train()


def _classify(clause: str) -> tuple[str, float]:
    words = _tokens(clause)
    if not words:
        return "other", 0.0

    total_examples = sum(_LABEL_COUNTS.values())
    vocab_size = max(1, len(_VOCABULARY))
    scores = {}
    for label, examples in _LABEL_COUNTS.items():
        token_total = sum(_WORD_COUNTS[label].values())
        score = math.log(examples / total_examples)
        for word in words:
            score += math.log((_WORD_COUNTS[label][word] + 1) / (token_total + vocab_size))
        scores[label] = score

    best = max(scores, key=scores.get)
    peak = scores[best]
    weights = {label: math.exp(score - peak) for label, score in scores.items()}
    probability = weights[best] / sum(weights.values())
    if probability < 0.38:
        return "other", probability
    return best, probability


def analyze_policy(policy_text: str) -> dict:
    """Classify clauses and return descriptive counts and shares."""
    clauses = _split_clauses(policy_text[:50000])
    if not clauses:
        return {
            "method": "Multinomial Naive Bayes trained on synthetic examples",
            "training_data": "synthetic policy clauses; uploaded policy is not added to training",
            "total_clauses": 0,
            "category_counts": {},
            "category_shares_pct": {},
            "clauses": [],
        }

    classified = []
    counts = Counter()
    for clause in clauses:
        category, confidence = _classify(clause)
        counts[category] += 1
        classified.append({
            "text": clause,
            "category": category,
            "label": CATEGORY_LABELS[category],
            "confidence_pct": round(confidence * 100),
        })

    total = len(classified)
    ordered = sorted(counts)
    return {
        "method": "Multinomial Naive Bayes trained on synthetic examples",
        "training_data": "synthetic policy clauses; uploaded policy is not added to training",
        "total_clauses": total,
        "category_counts": {key: counts[key] for key in ordered},
        "category_shares_pct": {key: round(counts[key] * 100 / total, 1) for key in ordered},
        "clauses": classified,
    }
