class DeferredComp::GrantsController < ApplicationController
  before_action :require_non_guest!
  before_action :set_grant, only: %i[edit update destroy]

  def new
    @grant = Current.family.deferred_comp_grants.new(kind: params[:kind].presence_in(DeferredComp::Grant::KINDS) || "units",
                                                     granted_on: Date.current, currency: Current.family.currency)
    @term_years = DeferredComp::Grant.usual_option_term_years(Current.family)
  end

  def create
    @grant = Current.family.deferred_comp_grants.new(grant_params)
    if @grant.save
      redirect_to deferred_comp_path, notice: t(".created")
    else
      @term_years = DeferredComp::Grant.usual_option_term_years(Current.family)
      render :new, status: :unprocessable_entity
    end
  end

  def edit
    @term_years = DeferredComp::Grant.usual_option_term_years(Current.family)
  end

  def update
    if @grant.update(grant_params)
      redirect_to deferred_comp_path, notice: t(".updated")
    else
      @term_years = DeferredComp::Grant.usual_option_term_years(Current.family)
      render :edit, status: :unprocessable_entity
    end
  end

  def destroy
    @grant.destroy!
    redirect_to deferred_comp_path, notice: t(".deleted")
  end

  private
    def set_grant
      @grant = Current.family.deferred_comp_grants.find(params[:id])
    end

    def grant_params
      params.require(:deferred_comp_grant).permit(:kind, :name, :granted_on, :strike_price, :expires_on, :exercised_quantity, :notes,
                                                  vestings_attributes: %i[id vests_on quantity _destroy])
    end
end
