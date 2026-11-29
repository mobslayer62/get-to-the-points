"""Add five more cards to the catalog (2 A, 2 A+, 1 S).

Cards are matched by name (unique), so running this on a database where
some of them were already added by hand (e.g. through the admin) updates
their stats instead of creating duplicates.
"""
from django.db import migrations

CARDS = [
    {
        "name": "Skating Rink",
        "description": "Lace up and pick up the pace!",
        "rarity": "A",
        "image_url": "https://drive.google.com/file/d/1TfclVP_19q1Q2Nvl789oXTSPCxhUYOi2/view?usp=sharing",
        "effect_type": "run_points_percent",
        "effect_value": 10,
        "special_threshold": 2000,
        "special_type": "run_distance",
        "special_value": 15,
    },
    {
        "name": "Shui Mu",
        "description": "A favorite stop on a campus stroll.",
        "rarity": "A",
        "image_url": "https://drive.google.com/file/d/1IZ1YQctGQhDHgI1BCoNPQi3wbeldViMU/view?usp=sharing",
        "effect_type": "walk_points_percent",
        "effect_value": 10,
        "special_threshold": 500,
        "special_type": "walk_distance",
        "special_value": 3,
    },
    {
        "name": "Engineering Building",
        "description": "Built for speed and precision.",
        "rarity": "A+",
        "image_url": "https://drive.google.com/file/d/1KZkzytVxE_R4QCtzix-_dIURGG4wQnGi/view?usp=sharing",
        "effect_type": "run_points_percent",
        "effect_value": 25,
        "special_threshold": 1000,
        "special_type": "run_distance",
        "special_value": 10,
    },
    {
        "name": "Practice Room",
        "description": "Every step is practice.",
        "rarity": "A+",
        "image_url": "https://drive.google.com/file/d/1GQBR8oPtzNG6V6AftsNHXLhw3377mrs2/view?usp=sharing",
        "effect_type": "walk_points_percent",
        "effect_value": 25,
        "special_threshold": 1000,
        "special_type": "walk_distance",
        "special_value": 12,
    },
    {
        "name": "Beijing Gate",
        "description": "A historic gateway to NTHU.",
        "rarity": "S",
        "image_url": "https://drive.google.com/file/d/1Les8piKE2sp0w9h4eUiJM_VbY7lk9T_A/view?usp=sharing",
        "effect_type": "run_points_percent",
        "effect_value": 40,
        "special_threshold": 1000,
        "special_type": "run_distance",
        "special_value": 20,
    },
]


def seed_cards(apps, schema_editor):
    Card = apps.get_model("Database", "Card")
    for data in CARDS:
        fields = dict(data)
        name = fields.pop("name")
        Card.objects.update_or_create(name=name, defaults=fields)


def unseed_cards(apps, schema_editor):
    Card = apps.get_model("Database", "Card")
    Card.objects.filter(name__in=[c["name"] for c in CARDS]).delete()


class Migration(migrations.Migration):

    dependencies = [
        ("Database", "0013_tutorial_bonus"),
    ]

    operations = [
        migrations.RunPython(seed_cards, unseed_cards),
    ]
