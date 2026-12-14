import { positionTooltip } from './tooltip';

// Drives a chart: shows the `data-tip` of the mark under the cursor in its shared tooltip_portal.

const ChartTip = {
  mounted() {
    this._mark = null;
    this.getTip = () => document.querySelector(this.el.dataset.tooltipTarget);

    this.show = (mark) => {
      const tipEl = this.getTip();
      if (!tipEl) return;
      this._mark = mark;
      tipEl.querySelector('[data-tooltip-slot]').textContent = mark.dataset.tip;
      positionTooltip(tipEl, mark);
      tipEl.classList.add('is-open');
      window.addEventListener('scroll', this.hide, true);
    };

    this.hide = () => {
      this._mark = null;
      this.getTip()?.classList.remove('is-open');
      window.removeEventListener('scroll', this.hide, true);
    };

    this.onOver = (e) => {
      const mark = e.target.closest('[data-tip]');
      if (mark && mark !== this._mark) this.show(mark);
    };

    this.el.addEventListener('mouseover', this.onOver);
    this.el.addEventListener('mouseleave', this.hide);
  },

  // A live chart re-renders under a resting cursor, so the open tip takes its mark's new text.
  updated() {
    if (!this._mark) return;
    if (this._mark.isConnected) this.show(this._mark);
    else this.hide();
  },

  destroyed() {
    this.hide();
    this.el.removeEventListener('mouseover', this.onOver);
    this.el.removeEventListener('mouseleave', this.hide);
  },
};

export default ChartTip;
